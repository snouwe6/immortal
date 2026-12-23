{
  description = "NixOS on a USB drive that survives being unplugged";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }: let
    pkgs = import nixpkgs { system = "x86_64-linux"; };
  in {
    nixosModules.default = ./modules/immortal.nix;

    # How it decides that the drive is out, against a make-believe /sys.
    checks.x86_64-linux.detector = pkgs.runCommand "immortal-detector" { } ''
      ${pkgs.pkgsStatic.busybox}/bin/busybox sh ${./tests/detector.sh} ${./tools/immortal.sh} ${./tools/one-pull.awk}
      touch $out
    '';

    # Pulls the system drive out of a running virtual machine: nix flake check -L
    checks.x86_64-linux.immortal = import ./tests/immortal.nix {
      inherit nixpkgs pkgs;
    };

    # The same on ext4, where it has to ask before it carries on.
    checks.x86_64-linux.ask = import ./tests/immortal-ask.nix {
      inherit nixpkgs pkgs;
    };

    # The rescue screen, with a desktop in the way that is frozen itself.
    checks.x86_64-linux.rescue = import ./tests/immortal-rescue.nix {
      inherit nixpkgs pkgs;
    };
  };
}
