# VM test: a desktop is on the screen when the drive goes, and stays frozen. The rescue
# screen has to take over, its shell has to work, and the desktop has to come back.
#   nix build .#checks.x86_64-linux.rescue
{ nixpkgs, pkgs }:
let
  inherit (import ./immortal-system.nix {
    inherit nixpkgs pkgs;
    fsType = "btrfs";
    memory = 1536;
    size = "12G";
    extra = {
      immortal.rescue = { enable = true; after = 5; user = "ann"; };
      users.users.ann = { isNormalUser = true; uid = 1000; password = "winter tale"; };
      # A real compositor, started the way a login screen does it: through logind.
      services.cage = { enable = true; user = "ann"; program = "${pkgs.foot}/bin/foot -f monospace:size=20 sh -c 'echo DESKTOP IS HERE; exec sleep infinity'"; environment.WLR_RENDERER = "pixman"; };
      hardware.graphics.enable = true;
      fonts.packages = [ pkgs.dejavu_fonts ];
      fonts.fontconfig.enable = true;
    };
  }) start image package;
in
pkgs.testers.runNixOSTest {
  name = "immortal-rescue";
  nodes = { };
  enableOCR = true;
  passthru = { inherit start; image = package; };
  testScript = ''
    import os, subprocess, time
    stick = os.environ["STICK"] = os.path.join(os.environ.get("TMPDIR", "/tmp"), "stick.qcow2")
    subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-q", "-f", "qcow2", "-F", "raw", "-b", "${image}", stick])
    machine = create_machine("${start}")
    out = lambda: machine.send_monitor_command("device_del stick")
    back = lambda: machine.send_monitor_command("device_add usb-storage,id=stick,drive=sys,serial=STICK")
    vt = lambda: machine.succeed("cat /sys/class/tty/tty0/active", timeout=60).strip()

    def see(words, seconds=30):
        """Wait until the screen says this. The machine itself can't be asked."""
        text = ""
        for _ in range(seconds // 2):
            text = machine.get_screen_text()
            if words.lower() in text.lower(): return text
            time.sleep(1)
        machine.screenshot("not-seen")
        back(); time.sleep(8) # or it can't be asked
        print("NOT SEEN:", machine.execute("cat /sys/class/tty/tty0/active /run/immortal/rescue-events; cat /sys/kernel/debug/dri/*/clients; journalctl -b -n 25 -o cat -u cage-tty1 -u systemd-logind", timeout=20)[1])
        raise Exception(f"the screen doesn't say {words!r}, but: {text}")

    try:
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("immortal.service")
        see("DESKTOP IS HERE", 60)
        assert vt() == "tty1"
        machine.succeed("systemctl start immortal-rescue")
        print("RESCUE in memory:", machine.succeed("du -m /run/immortal-rescue/image; free -m | sed -n 2p"))
        machine.fail("runuser -u ann -- cat /run/immortal-rescue/hash")
        machine.succeed("echo 3 > /proc/sys/vm/drop_caches")

        # A look at it with the drive in place.
        machine.succeed("systemd-run --unit=look immortal screen")
        see("your drive is fine")
        machine.send_key("d")
        see("DESKTOP IS HERE")
        assert vt() == "tty1" and "shell is in memory" in machine.succeed("immortal")
        machine.succeed("echo 3 > /proc/sys/vm/drop_caches")

        # 1. It takes over from a frozen desktop, and the shell works without the drive.
        machine.succeed("systemctl kill -s STOP --kill-whom=all cage-tty1.service")
        out()
        see("Waiting for your drive")
        machine.screenshot("menu")
        machine.send_key("s"); time.sleep(1)
        machine.send_chars("wrong\n"); time.sleep(4)
        see("Waiting for your drive")
        machine.send_key("s"); time.sleep(1)
        machine.send_chars("winter tale\n")
        see("Your files are on the drive")
        machine.send_chars("nvim --version | head -1 > /run/immortal/proof; lsusb >> /run/immortal/proof; ls /home >> /run/immortal/proof 2>&1; echo $((6*7)) >> /run/immortal/proof\n")
        time.sleep(4)
        machine.screenshot("shell")
        back()
        see("Your drive is back")
        machine.succeed("systemctl kill -s CONT --kill-whom=all cage-tty1.service", timeout=60) # what the drive's return does
        machine.send_chars("exit\n")
        see("DESKTOP IS HERE")
        assert vt() == "tty1"
        proof = machine.succeed("cat /run/immortal/proof")
        print("RESCUE proof:", proof)
        assert "NVIM" in proof and "Bus 00" in proof and "42" in proof and "cannot access '/home'" in proof
        print("RESCUE the shell worked, and the desktop came back")

        # 2. Even the login service is stuck, which has to allow the switch. Nobody touches a key.
        machine.wait_until_succeeds("[ $(ls /var/log/immortal/*.txt | wc -l) = 1 ]", timeout=30)
        machine.succeed("systemctl kill -s STOP --kill-whom=all systemd-logind.service cage-tty1.service")
        out()
        see("Waiting for your drive")
        back()
        machine.succeed("systemctl kill -s CONT --kill-whom=all systemd-logind.service cage-tty1.service", timeout=60)
        see("DESKTOP IS HERE")
        assert vt() == "tty1"
        machine.succeed("systemctl is-active cage-tty1 systemd-logind immortal")
        print("RESCUE took the screen without the login service, and gave it back by itself")

        # 3. A short pull never shows it.
        machine.wait_until_succeeds("[ $(ls /var/log/immortal/*.txt | wc -l) = 2 ]", timeout=30)
        out(); time.sleep(2); back(); time.sleep(8)
        assert vt() == "tty1"
        machine.wait_until_succeeds("[ $(ls /var/log/immortal/*.txt | wc -l) = 3 ]", timeout=30)
        reports = machine.succeed("tail -n +1 /var/log/immortal/*.txt")
        print("RESCUE steps:", [line.strip() for line in reports.split("\n") if "rescue" in line or "shell" in line or "login service" in line][:12])
        assert reports.count("the rescue screen is shown") == 2 and reports.count("somebody opened the shell") == 1
        assert "took the screen without it" in reports
        # A new password counts at once.
        old = machine.succeed("cat /run/immortal-rescue/hash")
        machine.succeed("echo 'ann:other' | chpasswd")
        machine.wait_until_succeeds("! grep -qxF '" + old.strip() + "' /run/immortal-rescue/hash", timeout=20)
        machine.fail("dmesg | grep -v 'immortal' | grep -iE 'BTRFS (error|critical)|forced readonly|Buffer I/O error on dev dm'")
        print("RESCUE all done")
    finally:
        machine.crash()
  '';
}
