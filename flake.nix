{
  description = "NixOS flake for hgd1-gpu1";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    NixVirt = {
      # Pinned because NixVirt's GitHub master can break; update deliberately.
      url = "github:AshleyYakeley/NixVirt/6d213ab42f72ba41c2eb4e6bdb97581c0642d942";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Temporary Minecraft VM (vms/minecraft/); remove both with it.
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-minecraft = {
      url = "github:Infinidoge/nix-minecraft";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      lib = nixpkgs.lib;

      mkHost = lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs; };
        modules = [
          inputs.NixVirt.nixosModules.default

          ./hardware-configuration.nix
          ./configuration.nix
          ./modules/boot-guard.nix
          ./modules/hardware-sensors.nix
          ./modules/containers.nix
          ./modules/laya.nix
          ./modules/virtualization
          ./vms/minecraft
        ];
      };
    in
    {
      nixosConfigurations.hgd1-gpu1 = mkHost;

      # Use while gaming: install the host runtime without reconciling pending
      # VM definitions or restarting/reloading the active libvirt daemon.
      nixosConfigurations.hgd1-gpu1-containers = mkHost.extendModules {
        modules = [
          ({ lib, ... }: {
            systemd.services.nixvirt.enable = lib.mkForce false;
            systemd.services.libvirtd = {
              restartIfChanged = false;
              reloadIfChanged = false;
              stopIfChanged = false;
            };
          })
        ];
      };

      # Alias for the first rebuild while the current hostname is still `nixos`.
      nixosConfigurations.nixos = mkHost;
    };
}
