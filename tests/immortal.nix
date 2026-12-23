# VM test for modules/immortal.nix: a system that lives entirely on a USB drive
# (GPT, FAT boot, btrfs with subvolumes) has it pulled out while
# it is writing, and pushed back in.
#   nix build .#checks.x86_64-linux.immortal
{ nixpkgs, pkgs }:
let
  system = nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      ../modules/immortal.nix
      "${nixpkgs}/nixos/modules/testing/test-instrumentation.nix"
      "${nixpkgs}/nixos/modules/profiles/minimal.nix"
      "${nixpkgs}/nixos/modules/image/repart.nix"
      (
        { config, ... }:
        {
          immortal = {
            enable = true;
            wwid = "QEMU_QEMU_HARDDISK_STICK-0:0";
            serial = "STICK";
            beepFor = 1000; # nobody is listening: it has to cope
            partitions = { "/" = 2; "/boot" = 1; };
          };
          services.lvm.enable = false; # the module has to win from this
          fileSystems."/" = { device = "none"; fsType = "btrfs"; options = [ "compress=zstd:3" "noatime" "commit=15" ]; };
          fileSystems."/boot" = { device = "none"; fsType = "vfat"; };
          boot.initrd.availableKernelModules = [ "xhci_pci" "usb_storage" "uas" "sd_mod" "btrfs" ];
          boot.kernelPackages = pkgs.linuxPackages_latest;
          boot.loader.grub.enable = false;
          environment.systemPackages = [ pkgs.python3Minimal ];
          system.stateVersion = "26.11";
          image.repart = {
            enable = true;
            name = "stick";
            partitions = {
              "10-boot".repartConfig = { Type = "esp"; Format = "vfat"; SizeMinBytes = "40M"; };
              "20-root" = {
                storePaths = [ config.system.build.toplevel ];
                repartConfig = {
                  Type = "root";
                  Format = "btrfs";
                  Label = "nixos";
                  MakeDirectories = "/home /var/log";
                  Subvolumes = "/home /var/log";
                  SizeMinBytes = "6500M";
                };
              };
            };
          };
        }
      )
    ];
  };
  top = system.config.system.build.toplevel;
  image = "${system.config.image.repart.image}/${system.config.image.filePath}";
  start = pkgs.writeShellScript "start" ''
    exec ${pkgs.qemu_test}/bin/qemu-kvm -m 768 -smp 1 -kernel ${top}/kernel -initrd ${top}/initrd \
      -append "$(cat ${top}/kernel-params) init=${top}/init console=ttyS0" \
      -device qemu-xhci -blockdev driver=qcow2,node-name=sys,file.driver=file,file.filename=$STICK \
      -device usb-storage,id=stick,drive=sys,serial=STICK \
      -blockdev driver=null-co,node-name=guest,size=1073741824,read-zeroes=on -device usb-storage,id=guest,drive=guest,serial=GUEST \
      -blockdev driver=null-co,node-name=stranger,size=$(stat -c %s ${image}),read-zeroes=on "$@" $QEMU_OPTS
  '';
in
pkgs.testers.runNixOSTest {
  name = "immortal";
  nodes = { };
  passthru = { inherit start; image = system.config.image.repart.image; };
  testScript = ''
    import os, struct, subprocess, time
    stick = os.environ["STICK"] = os.path.join(os.environ.get("TMPDIR", "/tmp"), "stick.qcow2")
    image = "${image}"
    subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-q", "-f", "qcow2", "-F", "raw", "-b", image, stick])
    machine = create_machine("${start}")
    out = lambda: machine.send_monitor_command("device_del stick")
    back = lambda: machine.send_monitor_command("device_add usb-storage,id=stick,drive=sys,serial=STICK")
    keeper = lambda: machine.execute("dmesg | grep immortal | tail -4 | cut -c16-150")[1].strip()

    # While the drive is out the machine can't be asked anything: even answering
    # takes a program from the drive. So it keeps a diary in memory, a few
    # lines a second: uptime, blocks written, Caps Lock light.
    DIARY = """
    exec 9<> <(:)
    light=$(echo /sys/class/leds/*capslock/brightness); light=''${light%% *}
    while :; do
      read -t 0.3 -u 9 # out of step with the light, which blinks once a second
      read up _ < /proc/uptime; read n < /run/n; read l < $light
      echo "''${up%.*} ''${n:-0} $l" >> /run/diary
    done
    """

    def diary():
        return [tuple(map(int, line.split())) for line in machine.succeed("cat /run/diary", timeout=120).splitlines()]

    def pull(seconds, during=lambda: None):
        """Pull the drive for a while; returns the blocks written while it was out, and the lights seen."""
        machine.succeed("echo 3 > /proc/sys/vm/drop_caches")
        start = int(float(machine.succeed("cat /proc/uptime").split()[0]))
        clock = time.time()
        out()
        during()
        time.sleep(seconds)
        back()
        end = start + int(time.time() - clock)
        for _ in range(60):
            last = diary()[-1][1]
            time.sleep(1)
            if diary()[-1][1] > last + 5: break
        else:
            raise Exception(f"did not carry on: {diary()[-3:]} {keeper()}")
        window = [d for d in diary() if start + 3 <= d[0] <= end - 1]
        return window[-1][1] - window[0][1], sorted({d[2] for d in window})

    try:
        machine.start()
        machine.wait_for_unit("multi-user.target")
        print(machine.succeed("findmnt -t btrfs,vfat; systemctl is-active immortal; ls /dev/mapper; free -m"))
        assert "/dev/mapper/system-part2" in machine.succeed("findmnt -no SOURCE /")
        # Somebody else's drive was plugged in from the start: it stays as it is.
        drives = machine.succeed("ls /sys/block | grep -c '^sd'").strip()
        layers = machine.succeed("cat /sys/block/dm-*/dm/name").split()
        print("PULL drives:", drives, "layers:", layers)
        assert drives == "2", "the other drive isn't there, so this shows nothing"
        assert all(name.startswith("system") for name in layers), "it put its layer on somebody else's drive"
        machine.send_monitor_command("device_del guest")
        machine.succeed("cat > /root/w.py <<'P'\nimport os,time,hashlib\nf=open('/home/data','wb'); log=open('/root/sums','w')\nfor i in range(1000000):\n    b=os.urandom(32768); f.write(b); f.flush(); os.fsync(f.fileno()); log.write(hashlib.sha256(b).hexdigest()+'\\n'); log.flush(); os.fsync(log.fileno()); open('/run/n','w').write(str(i+1)+'\\n'); time.sleep(0.05)\n    if os.path.exists('/run/stop'): break\nP\nsystemd-run --unit=writer python3 /root/w.py")
        machine.succeed("cat > /run/diary.sh <<'D'\n" + DIARY + "\nD\nsystemd-run --unit=diary bash /run/diary.sh")
        machine.sleep(4)

        for seconds in (6, 45):
            written, lights = pull(seconds)
            print(f"PULL {seconds}s: {written} blocks written while out, Caps Lock {lights}, then carried on. {keeper()}")
            assert written == 0 and lights == [0, 1]
            machine.succeed("python3 -c 'print(1)'") # new programs start again

        # The port says so at once, and the recorder saw who got stuck on what.
        times = machine.succeed("dmesg | grep -E 'USB disconnect|immortal: waiting' | sed 's/^\\[ *//; s/\\].*//' | tail -n +2") .split() # the first one is the guest
        delays = [float(b) - float(a) for a, b in zip(times[::2], times[1::2])]
        print("PULL noticed after", delays)
        signals = machine.succeed("dmesg | grep -o 'noticed by .*)'").split("\n")[:-1]
        print("PULL noticed by", signals)
        assert signals and all("the USB port" in s for s in signals), "it was not the USB port that told"
        assert max(delays) < 1
        machine.wait_until_succeeds("[ $(ls /var/log/immortal/*.txt | wc -l) = 2 ]", timeout=30) # one for each pull
        report = machine.succeed("tail -n +1 /var/log/immortal/*.txt")
        print("REPORT", report)
        each = machine.succeed("grep -c 'immortal: back on' /var/log/immortal/*.txt").split()
        assert len(each) == 2 and all(line.endswith(":1") for line in each), f"a report has another pull in it: {each}"
        assert report.count("stuck at") == 2 and "Not recorded" not in report, "the recorder is missing from a report"
        unplugged = [float(line.split()[0]) for line in report.split("\n") if "USB disconnect" in line]
        print("PULL unplugged, seconds before it was noticed:", unplugged)
        assert len(unplugged) == 2 and all(-1 < t <= 0.2 for t in unplugged), "the kernel's times are wrong"
        history = machine.succeed("immortal history")
        print("PULL history:", history)
        assert history.count("moved from port") == 2 and "sda -> sda" in history and "Mbit/s" in history, "no summary"
        for words in ("noticed by the USB port", "let go of the old disk", "not changed meanwhile", "the layer carries on", "USB disconnect"):
            assert words in report, f"the report doesn't say: {words}"
        assert "Saved." in machine.succeed("immortal move")
        assert "/home/data" in report or "/root/sums" in report, "the writer is not in the report"

        # It gets its name back, and the keeper can't even see the drive's files.
        machine.succeed("dmesg | grep 'back on sda'")
        machine.succeed("ls -d /proc/$(systemctl show immortal -p MainPID --value)/root/run/immortal/keeper.sh")
        machine.fail("ls -d /proc/$(systemctl show immortal -p MainPID --value)/root/nix")
        machine.succeed("systemctl is-active systemd-logind systemd-udevd systemd-journald immortal")
        def flap():
            for i in range(5):
                time.sleep(0.4); back(); time.sleep(1 + i % 3); out()
        pull(6, flap)
        print("PULL six quick pulls in a row: carried on")

        def stranger():
            time.sleep(2)
            machine.send_monitor_command("device_add usb-storage,id=other,drive=stranger,serial=OTHER")
            time.sleep(6)
        written, _ = pull(6, stranger)
        assert written == 0, "took somebody else's drive"
        machine.send_monitor_command("device_del other")
        print("PULL somebody else's drive of the same size: ignored")

        machine.succeed("touch /run/stop; sleep 2; sync")
        print(machine.succeed("python3 -c \"import hashlib; d=open('/home/data','rb'); s=open('/root/sums').read().split(); assert all(hashlib.sha256(d.read(32768)).hexdigest()==x for x in s); print('ALL', len(s), 'BLOCKS GOOD')\""))
        print(machine.succeed("btrfs scrub start -B / | grep -i error; btrfs device stats -c /"))
        machine.fail("dmesg | grep -v 'immortal' | grep -iE 'BTRFS (error|critical)|forced readonly|Buffer I/O error on dev dm'")

        # Last, since there is no way back: pretend another computer saved to it.
        with open(image, "rb") as f:
            f.seek(1024 + 128 + 32) # the second partition's first sector
            generation = struct.unpack("<Q", f.read(8))[0] * 512 + 65536 + 72
        out(); time.sleep(3)
        machine.send_monitor_command(f'qemu-io sys "write -P 1 {generation + 2} 1"')
        back()
        machine.wait_for_console_text("NOT reconnecting: the drive was changed elsewhere", timeout=30)
        time.sleep(8)
        assert "back on" not in machine.get_console_log().split("NOT reconnecting")[-1], "took a changed drive"
        print("PULL a drive that was changed meanwhile: refused")
    finally:
        machine.crash() # or a failed run leaves the VM behind
  '';
}
