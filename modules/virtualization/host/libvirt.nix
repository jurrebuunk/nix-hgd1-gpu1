{ inputs, pkgs, ... }:

let
  singleGpuHook = import ./single-gpu-hook.nix { inherit pkgs; };
in
{
  virtualisation.libvirtd = {
    enable = true;
    qemu = {
      package = pkgs.qemu_kvm;
      runAsRoot = true;
      swtpm.enable = true;
    };
    # A VM with a passed-through GPU can't be suspended (VFIO has no
    # migration support), so the default "suspend" failed and the host killed
    # Windows on reboot. Shut it down cleanly instead; the next boot then
    # starts it fresh from the current definition.
    onShutdown = "shutdown";
    shutdownTimeout = 180;
  };

  virtualisation.libvirt = {
    enable = true;
    swtpm.enable = true;

    connections."qemu:///system".networks = [
      {
        definition = inputs.NixVirt.lib.network.writeXML (
          inputs.NixVirt.lib.network.templates.bridge {
            name = "default";
            uuid = "70b08691-28dc-4b47-90a1-45bbeac9ab5a";
            bridge_name = "virbr0";
            subnet_byte = 122;
          }
        );
        active = true;
        restart = null;
      }
    ];
  };

  programs.virt-manager.enable = true;
  virtualisation.spiceUSBRedirection.enable = true;
  virtualisation.libvirtd.hooks.qemu."single-gpu-prepare" =
    "${singleGpuHook}/bin/libvirt-qemu-single-gpu-prepare";

  networking.firewall.trustedInterfaces = [ "virbr0" ];

  users.users.jurre.extraGroups = [
    "kvm"
    "libvirtd"
  ];

  environment.systemPackages = with pkgs; [
    libvirt
    pciutils
    qemu_kvm
    swtpm
    virt-manager
    virtio-win
  ];

  systemd.services.nixvirt = {
    # Do not fail the entire NixOS switch if BIOS virtualization/SVM is disabled.
    unitConfig.ConditionPathExists = "/dev/kvm";

    # NixVirt/libvirt calls should never leave boot or nixos-rebuild stuck forever.
    serviceConfig.TimeoutStartSec = "45s";
  };
}
