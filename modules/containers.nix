{ config, lib, ... }:

let
  containers = config.virtualisation.oci-containers.containers;
in
{
  # Extend the standard container submodule so payload scopes, not just the
  # systemd wrapper processes, land inside the aggregate resource budget.
  options.virtualisation.oci-containers.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        config.extraOptions = lib.mkAfter [ "--cgroup-parent=compute.slice" ];
      }
    );
  };

  config = {
    virtualisation.podman = {
      enable = true;
      dockerCompat = false;
      dockerSocket.enable = false;
      # Keep rollback images and model caches; clean up deliberately.
      autoPrune.enable = false;
    };
    virtualisation.oci-containers.backend = "podman";
    # The NixOS Podman module otherwise enables these Unix API sockets.
    systemd.sockets.podman.enable = false;
    systemd.user.sockets.podman.enable = false;

    # Rootful, Nix-managed services only. No container API socket is enabled.
    virtualisation.containers.containersConf.settings.engine.cgroup_manager = "systemd";

    # A top-level sibling of system.slice, sharing host core 0 (CPUs 0,8) with
    # host services, IRQs and QEMU's emulator/vhost threads. Keep it off the
    # VM's pinned cores: there it stole time from the game's vCPUs. The low
    # weight lets host networking and QEMU win on core 0.
    # Never change machine.slice or the running VM's pinning here.
    systemd.slices.compute = {
      description = "Bounded, low-priority CPU compute containers";
      sliceConfig = {
        AllowedCPUs = "0 8";
        CPUQuota = "200%";
        CPUWeight = 10;
        MemoryAccounting = true;
        # Laya idles at ~6.5 GiB with English + Vega warm and needs >8 GiB
        # for long-context Vega requests. Host has 64G, the gaming VM takes
        # ~43.4G (42G guest) and the Minecraft VM 6G, so 11G leaves ~2.5G for
        # the host. No swap: do not raise further.
        MemoryHigh = "10752M";
        MemoryMax = "11G";
        MemorySwapMax = 0;
        IOAccounting = true;
        IOWeight = 10;
        TasksMax = 4096;
      };
    };

    systemd.services = lib.mapAttrs' (
      _: container:
      lib.nameValuePair container.serviceName {
        serviceConfig = {
          Slice = "compute.slice";
          RestartSec = "5s";
        };
        unitConfig = {
          StartLimitIntervalSec = 60;
          StartLimitBurst = 5;
        };
      }
    ) containers;

    assertions = lib.mapAttrsToList (name: container: {
      assertion = container.podman.user == "root";
      message = "Compute container ${name} must use rootful Podman for the system compute.slice budget. Rootless development containers are separate and not covered by this budget.";
    }) containers;

    systemd.tmpfiles.rules = [
      "d /var/lib/compute 0750 root root -"
    ];
  };
}
