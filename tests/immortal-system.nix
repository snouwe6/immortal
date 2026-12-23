# The virtual system for the tests: everything on one USB drive (GPT, FAT boot, and
# btrfs or ext4), plus somebody else's drive that is there from the start.
{ nixpkgs, pkgs, fsType, extra ? { }, memory ? 768, size ? "6500M" }:
let
  system = nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      ../modules/immortal.nix
      extra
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
          fileSystems."/" = {
            device = "none";
            inherit fsType;
            options = [ "noatime" ] ++ nixpkgs.lib.optionals (fsType == "btrfs") [ "compress=zstd:3" "commit=15" ];
          };
          fileSystems."/boot" = { device = "none"; fsType = "vfat"; };
          boot.initrd.availableKernelModules = [ "xhci_pci" "usb_storage" "uas" "sd_mod" fsType ];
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
                  Format = fsType;
                  Label = "nixos";
                  MakeDirectories = "/home /var/log";
                  SizeMinBytes = size;
                } // nixpkgs.lib.optionalAttrs (fsType == "btrfs") { Subvolumes = "/home /var/log"; };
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
    exec ${pkgs.qemu_test}/bin/qemu-kvm -m ${toString memory} -smp 1 -kernel ${top}/kernel -initrd ${top}/initrd \
      -append "$(cat ${top}/kernel-params) init=${top}/init console=ttyS0" \
      -device qemu-xhci -blockdev driver=qcow2,node-name=sys,file.driver=file,file.filename=$STICK \
      -device usb-storage,id=stick,drive=sys,serial=STICK \
      -blockdev driver=null-co,node-name=guest,size=1073741824,read-zeroes=on -device usb-storage,id=guest,drive=guest,serial=GUEST \
      -blockdev driver=null-co,node-name=stranger,size=$(stat -c %s ${image}),read-zeroes=on "$@" $QEMU_OPTS
  '';
in
{ inherit start image; package = system.config.image.repart.image; }
