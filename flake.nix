{
  description = "NixOS on a USB drive that survives being unplugged";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }: {
    nixosModules.default = ./modules/immortal.nix;

    # Pulls the system drive out of a running virtual machine: nix flake check -L
    checks.x86_64-linux.immortal = import ./tests/immortal.nix {
      inherit nixpkgs;
      pkgs = import nixpkgs { system = "x86_64-linux"; };
    };
  };
}
