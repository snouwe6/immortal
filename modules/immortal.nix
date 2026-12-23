# Immortal: the drive can be pulled out and pushed back in: the system waits instead of
# breaking. Everything goes through a layer (dm-multipath, made for server
# disks) that holds reads and writes while the drive is gone and carries on when
# the same drive returns, even under a new name. While it's out, whatever needs
# the disk freezes, what is already in memory keeps going, and Caps Lock blinks.
# If something else wrote to the drive meanwhile, it is refused: then hold power. Only
# btrfs can tell; with anything else it asks first: Caps Lock blinks fast, hold it.
#
# Tried in a VM: nix build .#checks.x86_64-linux.immortal
{ config, lib, pkgs, ... }:

let
  cfg = config.immortal;
  tools = cfg.package;
  conf = pkgs.writeText "multipath.conf" ''
    defaults {
      user_friendly_names no
      allow_usb_devices yes     # it skips them otherwise
      find_multipaths no
      no_path_retry queue       # wait for the drive, however long
      queue_without_daemon yes  # it only sets things up; the keeper takes over
      flush_on_last_del never   # keep the layer when its only drive is gone
      deferred_remove no
      polling_interval 1
      max_polling_interval 2
      path_checker tur
    }
    blacklist {
      devnode ".*"
      wwid ".*"                 # other drives are none of our business
    }
    blacklist_exceptions {
      devnode "^sd[a-z]+$"
      wwid "${cfg.wwid}"
      property ".*"
    }
    multipaths {
      multipath {
        wwid "${cfg.wwid}"
        alias system
      }
    }
  '';
  # Its device rules, with the /usr/bin paths NixOS doesn't have put right.
  rules = pkgs.runCommand "multipath-rules" { } ''
    mkdir -p $out/lib/udev/rules.d
    cp ${tools}/lib/udev/kpartx_id $out/lib/udev/
    cp ${tools}/lib/udev/rules.d/*.rules $out/lib/udev/rules.d/
    rm $out/lib/udev/rules.d/68-del-part-nodes.rules
    sed -i 's#DMSETUP=.*#DMSETUP=${pkgs.lvm2.bin}/bin/dmsetup#' $out/lib/udev/kpartx_id
    sed -i \
      -e "s#\"kpartx_id #\"$out/lib/udev/kpartx_id #; s#/usr/lib/udev/kpartx_id#$out/lib/udev/kpartx_id#" \
      -e 's#/usr/bin/rm#${pkgs.coreutils}/bin/rm#g' \
      -e 's#/usr/bin/logger#${pkgs.util-linux}/bin/logger#g' \
      -e 's#/usr/bin/\(systemctl\|systemd-run\|udevadm\)#${config.systemd.package}/bin/\1#g' \
      $out/lib/udev/rules.d/*.rules
  '';
  honestWrites = ''
    ACTION=="add|change", SUBSYSTEM=="scsi_disk", SUBSYSTEMS=="usb", ATTRS{serial}=="${cfg.serial}", ATTR{cache_type}="write through"
  '';
  # A few megabytes that can play a sound with no drive: the beeper and the parts of
  # PipeWire it loads, all in one folder. Links to the packages they came from are
  # wiped, or each would bring its whole family along (ffmpeg and more).
  beepFiles = pkgs.runCommandCC "immortal-beep-files" {
    buildInputs = [ cfg.sound ];
    nativeBuildInputs = [ pkgs.pkg-config pkgs.nukeReferences ];
  } ''
    mkdir -p $out/{support,audioconvert}
    cd $out
    $CC -O2 -Wall ${../tools/immortal-beep.c} -o immortal-beep $(pkg-config --cflags --libs libpipewire-0.3) -lm
    cp ${cfg.sound}/lib/pipewire-0.3/libpipewire-module-{protocol-native,client-node,adapter}.so .
    cp ${cfg.sound}/lib/spa-0.2/support/libspa-support.so support/
    cp ${cfg.sound}/lib/spa-0.2/audioconvert/libspa-audioconvert.so audioconvert/
    for f in immortal-beep *.so */*.so; do ldd $f; done | sed -n 's|.*=> \(/nix/[^ ]*\).*|\1|p' | sort -u |
      while read -r library; do cp -n "$library" . ; done
    chmod -R u+w .
    find . -type f -exec nuke-refs {} +
    cat > client.conf <<'END'
    context.properties = { log.level = 0 }
    context.spa-libs = {
      audio.convert.* = audioconvert/libspa-audioconvert
      support.* = support/libspa-support
    }
    context.modules = [
      { name = libpipewire-module-protocol-native }
      { name = libpipewire-module-client-node }
      { name = libpipewire-module-adapter }
    ]
    END
  '';
  # Notes who gets stuck while the drive is out. Static: it brings nothing along.
  recorder = pkgs.pkgsStatic.runCommandCC "immortal-recorder" { } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Wextra -static ${../tools/immortal-recorder.c} -o $out/bin/immortal-recorder
  '';
  # Waits for Caps Lock to be held. Static too.
  asker = pkgs.pkgsStatic.runCommandCC "immortal-ask" { } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Wextra -static ${../tools/immortal-ask.c} -o $out/bin/immortal-ask
  '';
  # The rescue screen, static like the others.
  rescuer = pkgs.pkgsStatic.runCommandCC "immortal-rescue" { buildInputs = [ pkgs.pkgsStatic.libxcrypt ]; } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Wextra -static ${../tools/immortal-rescue.c} -o $out/bin/immortal-rescue -lcrypt
  '';
  # The world of its shell: a few tools with everything they need, in one compressed
  # file. It is copied to memory, and only what is used gets unpacked.
  rescueTools = pkgs.buildEnv { name = "rescue-tools"; paths = cfg.rescue.packages; pathsToLink = [ "/bin" "/share/terminfo" "/share/nvim" ]; };
  rescueImage = pkgs.runCommand "immortal-rescue-image" { nativeBuildInputs = [ pkgs.squashfsTools ]; closure = pkgs.closureInfo { rootPaths = [ rescueTools ]; }; } ''
    mkdir -p root/{nix/store,etc/rescue,dev,proc,sys,run,tmp,root}
    xargs -a $closure/store-paths cp -a -t root/nix/store
    chmod -R u+w root
    ln -s ${rescueTools} root/env
    echo 'root:x:0:0:root:/root:/env/bin/zsh' >root/etc/passwd
    echo 'root:x:0:' >root/etc/group
    cp ${../tools/rescue.zshrc} root/etc/rescue/.zshrc
    size=$(du -s --apparent-size --block-size=1000000 root | cut -f1)
    if [ "$size" -gt ${toString cfg.rescue.maxSize} ]; then
      echo "The rescue shell would be $size MB, and immortal.rescue.maxSize is ${toString cfg.rescue.maxSize}." >&2; exit 1
    fi
    mksquashfs root $out -all-root -no-progress -quiet -comp zstd -Xcompression-level 19
    echo "rescue shell: $size MB, $(du --apparent-size --block-size=1000000 $out | cut -f1) MB in memory"
  '';
  # Only the scrambled form of the password, as the system itself keeps it.
  notePassword = pkgs.writeShellScript "note-password" ''
    umask 077
    ${pkgs.gawk}/bin/awk -F: -v who=${lib.escapeShellArg cfg.rescue.user} '$1 == who { print $2 }' /etc/shadow >/run/immortal-rescue/hash.new
    ${pkgs.coreutils}/bin/mv /run/immortal-rescue/hash.new /run/immortal-rescue/hash
  '';
  command = pkgs.writeShellScriptBin "immortal" ''
    reports=/var/log/immortal
    case "''${1:-status}" in
      status)
        if systemctl is-active -q immortal; then echo "Immortal is $(</run/immortal/status)."
          [ ! -x /run/immortal/immortal-rescue ] || if systemctl is-active -q immortal-rescue; then echo "The rescue shell is in memory."; else echo "The rescue shell isn't loaded yet; the screen works."; fi
        else echo "Immortal is OFF."; fi
        echo "Pulls on record: $(ls -1 $reports 2>/dev/null | wc -l). Last one: $(ls -1 $reports 2>/dev/null | tail -1)"
        journalctl -k -b -q -o short --no-pager -t immortal 2>/dev/null | tail -4 ;;
      report) # the last pull, or the one you name
        name=''${2:-$(ls -1 $reports 2>/dev/null | tail -1)}
        [ -n "$name" ] || { echo "No pulls recorded yet."; exit; }
        exec ''${PAGER:-less} "$reports/$name" ;;
      reports) ls -1 $reports 2>/dev/null ;;
      history) # one line for each pull
        for f in $reports/*.txt; do
          [ -e "$f" ] || { echo "No pulls recorded yet."; break; }
          read -r first <"$f"
          at=$(basename "$f" .txt); time=''${at#*_}
          echo "''${at%_*} ''${time//-/:}  ''${first#Summary: }"
        done ;;
      move) # before moving the cable on purpose
        systemctl is-active -q immortal || { echo "Immortal is OFF. Don't unplug the drive."; exit 1; }
        echo "Saving everything to the drive..."
        sync
        echo "Saved. Now move the cable to the other port, within a minute or so."
        echo "Caps Lock blinks until the drive is back. Afterwards: immortal history" ;;
      screen) # look at the rescue screen, with the drive in place
        [ -x /run/immortal/immortal-rescue ] || { echo "The rescue screen isn't switched on (immortal.rescue.enable)."; exit 1; }
        [ "$EUID" = 0 ] || exec /run/wrappers/bin/sudo "$0" screen
        exec ${pkgs.util-linux}/bin/nsenter -t "$(${config.systemd.package}/bin/systemctl show -p MainPID --value immortal)" --mount --root --wd=/ /immortal-rescue show ;;
      beep) # hear the alarm without pulling anything
        export PIPEWIRE_MODULE_DIR=${beepFiles} SPA_PLUGIN_DIR=${beepFiles} PIPEWIRE_CONFIG_DIR=${beepFiles}
        exec ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 --library-path ${beepFiles} ${beepFiles}/immortal-beep ;;
      *) echo "usage: immortal [status | move | history | report [name] | reports | screen | beep]"; exit 2 ;;
    esac
  '';
  btrfsPartition = lib.optionalString (config.fileSystems."/".fsType == "btrfs") (toString cfg.partitions."/");
  # Fills /run (memory) with the keeper and everything it uses.
  startKeeper = pkgs.writeShellScript "start-immortal" ''
    set -e
    K=/run/immortal
    ${pkgs.coreutils}/bin/mkdir -p $K/lib
    cd $K
    ${pkgs.coreutils}/bin/cp -f ${pkgs.pkgsStatic.busybox}/bin/busybox ${pkgs.lvm2.bin}/bin/dmsetup ${recorder}/bin/immortal-recorder ${asker}/bin/immortal-ask .
    ${pkgs.coreutils}/bin/cp -f ${../tools/immortal.sh} keeper.sh
    ${pkgs.coreutils}/bin/cp -f ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 ld.so
    ${pkgs.glibc.bin}/bin/ldd ${pkgs.lvm2.bin}/bin/dmsetup | while read -r _ _ library _; do
      case $library in /nix/*) ${pkgs.coreutils}/bin/cp -f "$library" lib/ ;; esac
    done
    ${lib.optionalString (cfg.beepFor != null) "${pkgs.coreutils}/bin/cp -rfT --no-preserve=mode,ownership ${beepFiles} beep; ${pkgs.coreutils}/bin/chmod +x beep/immortal-beep"}
    ${lib.optionalString cfg.rescue.enable "${pkgs.coreutils}/bin/cp -f ${rescuer}/bin/immortal-rescue ."}
    # Only /dev, /sys, /proc and /run exist in there; /run holds the keeper itself.
    for d in dev sys proc run; do
      ./busybox mkdir -p $d
      ./busybox mount --rbind /$d $K/$d
    done
    exec ./busybox chroot $K /busybox sh $K/keeper.sh system "${cfg.serial}" "${btrfsPartition}" "/run/user/${toString cfg.beepFor}" "${lib.optionalString cfg.rescue.enable (toString cfg.rescue.after)}"
  '';
in
{
  options.immortal = {
    enable = lib.mkEnableOption "waiting for the system drive when it is unplugged";
    wwid = lib.mkOption {
      type = lib.types.str;
      description = "The drive's id: udevadm info /dev/sdX | sed -n 's/^E: ID_SERIAL=//p'";
      example = "Maker_Model_0123456789AB-0:0";
    };
    serial = lib.mkOption {
      type = lib.types.str;
      description = "The USB device's serial number: the first ATTRS{serial} in udevadm info -a /dev/sdX";
      example = "0123456789AB";
    };
    beepFor = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = "Beep through this user's speakers (their number) when the drive drops out.";
    };
    sound = lib.mkOption {
      type = lib.types.package;
      default = pkgs.pipewire;
      description = "PipeWire, the same one the desktop runs.";
    };
    partitions = lib.mkOption {
      type = lib.types.attrsOf lib.types.int;
      description = "Which partition of the drive each mount point is.";
      example = { "/" = 2; "/boot" = 1; };
    };
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.multipath-tools;
    };
    rescue = {
      enable = lib.mkEnableOption "a screen with a small shell, kept in memory, for when the drive stays away";
      after = lib.mkOption {
        type = lib.types.ints.positive;
        default = 20;
        description = "Show it after this many seconds. A question is shown right away.";
      };
      user = lib.mkOption {
        type = lib.types.str;
        description = "Whose password opens the shell. The shell has all rights, so it should be somebody who has them anyway.";
      };
      packages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = with pkgs; [
          zsh coreutils util-linux gnugrep gnused gawk findutils less ncurses procps # the basics
          neovim-unwrapped btop
          btrfs-progs smartmontools usbutils # drives
          iproute2 iputils openssh # the network, as long as it lasts
        ];
        defaultText = lib.literalMD "zsh, Neovim, btop, ssh, and tools for drives, USB and the network";
        description = "What the shell has. zsh has to be there.";
      };
      maxSize = lib.mkOption {
        type = lib.types.ints.positive;
        default = 500;
        description = "The most it may be, in MB, unpacked. More, and the system doesn't build.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Mount the layer by its own name: by label or UUID, the bare drive can win.
    fileSystems = lib.mapAttrs (_: part: { device = lib.mkForce "/dev/mapper/system-part${toString part}"; }) cfg.partitions;

    services.lvm.enable = lib.mkForce true; # for its device-mapper rules
    boot.initrd.services.lvm.enable = lib.mkForce true;

    environment.etc."multipath.conf".source = conf;
    environment.systemPackages = [ tools command ];
    services.udev.packages = [ rules ];

    # The bridge chip says "written" while data is still in its cache, and that is
    # lost with the power. Make it say so only once it's true.
    services.udev.extraRules = honestWrites;

    boot.initrd = {
      kernelModules = [ "dm-multipath" "dm-service-time" ];
      services.udev.packages = [ rules ];
      services.udev.rules = honestWrites;
      systemd = {
        contents."/etc/multipath.conf".source = conf;
        storePaths = [ "${tools}" "${pkgs.coreutils}/bin/rm" "${pkgs.util-linux}/bin/logger" "${rules}/lib/udev/kpartx_id" "${pkgs.lvm2.bin}/bin/dmsetup" ];
        services.multipathd = {
          description = "Hold the system drive";
          wantedBy = [ "sysinit.target" ];
          before = [ "sysinit.target" "initrd-root-device.target" ];
          after = [ "systemd-udevd.service" "systemd-modules-load.service" ];
          unitConfig.DefaultDependencies = false;
          serviceConfig.ExecStart = "${tools}/bin/multipathd -d -s";
        };
      };
    };

    # The recorder's report starts out in memory; keep it once the drive is back.
    # Loaded when starting up is done, so that doesn't take longer.
    systemd.timers.immortal-rescue = lib.mkIf cfg.rescue.enable {
      wantedBy = [ "timers.target" ];
      timerConfig.OnBootSec = "1min";
    };
    systemd.paths.immortal-rescue-password = lib.mkIf cfg.rescue.enable {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/etc/shadow";
    };

    systemd.paths.immortal-report = {
      wantedBy = [ "multi-user.target" ];
      # A mark for each finished pull. (It can't watch flight/*/ itself: with a * in the
      # path, only new folders are noticed, not what appears in them.)
      pathConfig.DirectoryNotEmpty = "/run/immortal/landed";
    };

    systemd.services = lib.mkMerge [
      # Waiting looks like hanging: systemd would kill these after three minutes,
      # and logind is what holds the login session.
      (lib.genAttrs [
        "systemd-journald"
        "systemd-logind"
        "systemd-machined"
        "systemd-oomd"
        "systemd-timesyncd"
        "systemd-udevd"
      ] (_: { serviceConfig.WatchdogSec = lib.mkForce 0; }))
      {
        immortal-report = {
          description = "Keep the report of the last pull";
          serviceConfig.Type = "oneshot";
          script = ''
            mkdir -p /var/log/immortal
            cd /var/log/immortal
            for mark in /run/immortal/landed/*; do
              [ -e "$mark" ] || continue
              notes=/run/immortal/flight/$(basename "$mark")
              began=$(cat "$notes/began")
              # The recorder watches for two more seconds, to see everything wake up.
              for try in $(seq 80); do [ -s "$notes/report.txt" ] && break; sleep 0.1; done
              # Straight from the kernel: the log service is stuck during a pull too, and
              # what it reads afterwards gets the time of that moment.
              ${pkgs.util-linux}/bin/dmesg --color=never >"$notes/around.txt"
              ${pkgs.gawk}/bin/awk -v last="$(cat "$notes/back.txt")" -v took="$(${pkgs.gawk}/bin/awk '/the layer carries on/ { print $1 }' "$notes/events.txt")" -f ${../tools/one-pull.awk} "$notes/around.txt" >"$notes/kernel.txt"
              {
                echo "Summary: $(cat "$notes/summary.txt")"
                printf '\nWhat happened, in seconds since it was noticed:\n'
                cat "$notes/events.txt"
                printf '\nWhat the kernel said about USB and the drive:\n'
                # Not every single read that was cut off, only how many.
                ${pkgs.gnugrep}/bin/grep -E ' usb [0-9]|usb-storage|uas|immortal:|multipath|BTRFS|Attached SCSI' "$notes/kernel.txt" | ${pkgs.gnugrep}/bin/grep -vE 'tag#|SerialNumber:' | tail -n 60 || true
                echo "Reads and writes that were cut off, and tried again: $(${pkgs.gnugrep}/bin/grep -c 'I/O error, dev sd' "$notes/kernel.txt" || true)"
                printf '\nWho had to wait. '
                # The recorder doesn't know the time zone.
                if [ -s "$notes/report.txt" ]; then sed "1s/@[0-9]*/$(date -d "@$began" '+%F %T')/" "$notes/report.txt"; else echo "Not recorded."; fi
              } >"$notes/whole.txt"
              name=$(date -d "@$began" +%F_%H-%M-%S)
              cp "$notes/whole.txt" "$name.new" && mv "$name.new" "$name.txt"
              rm -r "$notes" "$mark"
            done
            ls -1 | head -n -20 | while read -r old; do rm -- "$old"; done
          '';
        };
        immortal-rescue = lib.mkIf cfg.rescue.enable {
          description = "Keep the rescue shell in memory";
          path = [ pkgs.util-linux pkgs.kmod ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            IOSchedulingClass = "idle";
          };
          script = ''
            cd /run && mkdir -p -m 700 immortal-rescue && cd immortal-rescue && mkdir -p root
            ${notePassword}
            cp ${rescueImage} image
            mount -t squashfs -o loop,ro,nosuid image root
          '';
          preStop = "umount -l /run/immortal-rescue/root; rm -f /run/immortal-rescue/image";
        };
        immortal-rescue-password = lib.mkIf cfg.rescue.enable {
          description = "The rescue shell follows a changed password";
          unitConfig.ConditionPathExists = "/run/immortal-rescue";
          serviceConfig = { Type = "oneshot"; ExecStart = notePassword; };
        };
        immortal = {
          description = "Reattach the system drive if nothing else can";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = startKeeper;
            WorkingDirectory = "/run";
            PrivateMounts = true; # its view of /dev and the rest stays its own
            # The log is on the drive: one line to it could block the rescue.
            StandardOutput = "null";
            StandardError = "null";
            Restart = "on-failure";
            OOMScoreAdjust = -1000;
            MemorySwapMax = 0;
          };
        };
      }
    ];
  };
}
