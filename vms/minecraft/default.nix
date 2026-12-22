# Temporary Minecraft server: a NixOS microVM on br0 (INFRA), 10.10.20.51.
# Everything about it lives in this folder; README.md says how to remove it.
{ inputs, pkgs, ... }:

let
  network = import ../../configs/hardware/network.nix;
  vm = import ./vm.nix;
in
{
  imports = [ inputs.microvm.nixosModules.host ];

  # Root-managed TAPs only; never expose bridges via qemu-bridge-helper.
  environment.etc."qemu/bridge.conf".text = "deny all\n";

  microvm = {
    stateDir = "/var/lib/microvms";
    vms.minecraft = {
      config = ./guest.nix;
      specialArgs = { inherit inputs vm; };
      autostart = true;
      # A deploy that changes mods or settings restarts the server.
      restartIfChanged = true;
    };
  };

  systemd.services = {
    # br0 belongs to NetworkManager, so attach the TAP right after microvm
    # creates it, before QEMU starts.
    "microvm-tap-interfaces@minecraft" = {
      overrideStrategy = "asDropin";
      serviceConfig.ExecStartPost = [
        "${pkgs.iproute2}/bin/ip link set ${vm.tap} master ${network.bridge}"
        "${pkgs.iproute2}/bin/ip link set ${vm.tap} up"
      ];
    };

    "microvm@minecraft" = {
      overrideStrategy = "asDropin";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        # Host core 0 (CPUs 0,8), like Laya: the gaming VM's pinned cores stay
        # untouched. Move it to a core of its own if the server lags.
        AllowedCPUs = "0 8";
        # If the host runs out of memory, the kernel kills this VM first,
        # never the gaming VM.
        OOMScoreAdjust = 1000;
      };
    };
  };
}
