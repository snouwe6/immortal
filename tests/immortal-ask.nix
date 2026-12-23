# VM test: the same system on ext4, where Immortal can't see whether the drive was
# changed meanwhile. It may not carry on until somebody holds Caps Lock.
#   nix build .#checks.x86_64-linux.ask
{ nixpkgs, pkgs }:
let
  inherit (import ./immortal-system.nix { inherit nixpkgs pkgs; fsType = "ext4"; }) start image package;
in
pkgs.testers.runNixOSTest {
  name = "immortal-ask";
  nodes = { };
  passthru = { inherit start; image = package; };
  testScript = ''
    import os, subprocess, time
    stick = os.environ["STICK"] = os.path.join(os.environ.get("TMPDIR", "/tmp"), "stick.qcow2")
    subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-q", "-f", "qcow2", "-F", "raw", "-b", "${image}", stick])
    machine = create_machine("${start}")
    out = lambda: machine.send_monitor_command("device_del stick")
    back = lambda: machine.send_monitor_command("device_add usb-storage,id=stick,drive=sys,serial=STICK")
    hold = lambda ms: machine.send_monitor_command(f"sendkey caps_lock {ms}")
    # What the machine sees while it can't be asked: uptime, blocks written, the status.
    DIARY = """
    exec 9<> <(:)
    while :; do
      read -t 0.3 -u 9
      read up _ < /proc/uptime; read n < /run/n; s=none; read s _ < /run/immortal/status
      echo "''${up%.*} ''${n:-0} $s" >> /run/diary
    done
    """
    try:
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("immortal.service")
        assert machine.succeed("findmnt -no SOURCE,FSTYPE /").split() == ["/dev/mapper/system-part2", "ext4"]
        machine.succeed("cat > /root/w.py <<'P'\nimport os,time,hashlib\nf=open('/home/data','wb'); log=open('/root/sums','w')\nfor i in range(1000000):\n    b=os.urandom(32768); f.write(b); f.flush(); os.fsync(f.fileno()); log.write(hashlib.sha256(b).hexdigest()+'\\n'); log.flush(); os.fsync(log.fileno()); open('/run/n','w').write(str(i+1)+'\\n'); time.sleep(0.05)\n    if os.path.exists('/run/stop'): break\nP\nsystemd-run --unit=writer python3 /root/w.py")
        machine.succeed("cat > /run/diary.sh <<'D'\n" + DIARY + "\nD\nsystemd-run --unit=diary bash /run/diary.sh")
        machine.sleep(4)

        out(); time.sleep(4); back()
        time.sleep(8) # nobody answers
        hold(1000); time.sleep(4) # a short press isn't an answer
        out(); time.sleep(3) # pulled again while it asks: the question starts over
        hold(4000); time.sleep(5) # and an answer without a drive counts for nothing
        back(); time.sleep(8)
        console = machine.get_console_log()
        assert "back on" not in console, "it didn't wait for an answer"
        assert "hold Caps Lock" in console, "it didn't ask"
        hold(4000)
        machine.wait_for_console_text("immortal: back on", timeout=20)
        time.sleep(4)

        diary = [line.split() for line in machine.succeed("cat /run/diary", timeout=60).splitlines()]
        states = [s for i, (_, _, s) in enumerate(diary) if i == 0 or diary[i - 1][2] != s]
        print("ASK states:", states)
        assert states == ["on", "waiting", "asking", "waiting", "asking", "on"], "the status went another way"
        asking = [int(n) for _, n, s in diary if s == "asking"]
        assert len(asking) > 20 and asking[0] == asking[-1], "it wrote before it was allowed to"
        assert int(diary[-1][1]) > asking[-1] + 5, "it didn't carry on"
        machine.wait_until_succeeds("ls /var/log/immortal/*.txt", timeout=30)
        report = machine.succeed("cat /var/log/immortal/*.txt")
        print("ASK report", report)
        for words in ("can't be checked", "gone again before there was an answer", "Caps Lock was held", "the layer carries on"):
            assert words in report, f"the report doesn't say: {words}"
        unplugged = [float(line.split()[0]) for line in report.split("\n") if "USB disconnect" in line]
        print("ASK unplugged at:", unplugged) # the second time while the log service was stuck as well
        assert len(unplugged) == 2 and -1 < unplugged[0] <= 0.2 and 10 < unplugged[1] < 25, "the kernel's times are wrong"

        machine.succeed("touch /run/stop; sleep 2; sync")
        print(machine.succeed("python3 -c \"import hashlib; d=open('/home/data','rb'); s=open('/root/sums').read().split(); assert all(hashlib.sha256(d.read(32768)).hexdigest()==x for x in s); print('ALL', len(s), 'BLOCKS GOOD')\""))
        machine.fail("dmesg | grep -iE 'EXT4-fs.*(error|warning)|Remounting filesystem read-only|Buffer I/O error on dev dm'")
        print("ASK carried on only after the answer")
    finally:
        machine.crash()
  '';
}
