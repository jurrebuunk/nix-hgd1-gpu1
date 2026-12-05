# CPU compute containers

Podman is configured in `modules/containers.nix`, imported by `flake.nix`.
Services use the standard NixOS `virtualisation.oci-containers` options. There
is no service in the runtime module itself, no GPU access and no API socket.
`modules/laya.nix` now adds the official CPU server, cache and private TCP/8000;
see [Laya deployment](laya.md) for its activation and live acceptance checks.
Rootful system services are managed by Nix/systemd;
ordinary rootless `podman run` containers have separate storage and are not
covered by this resource policy.

## Resource and gaming boundary

The host is a Ryzen 7 5700X (8 cores / 16 threads), with approximately 64 GiB
RAM. On 2026-12-01, Windows was running with 48 GiB and 16 vCPUs. The working
checkout's pending 14-vCPU definition is not the running VM configuration.
**Do not change, redefine, stop, or restart the gaming VM as part of this setup.**
Existing uncommitted gaming/CPU changes are unrelated to the container module.

All Nix-managed OCI container payloads get `--cgroup-parent=compute.slice`;
their systemd wrapper units also use this slice. This avoids the trap of
limiting just Podman's launcher while payloads live in an unrestricted scope.

The aggregate policy is:

| Setting | Budget |
| --- | --- |
| CPUs | `0,8` (host core 0), off the VM's pinned cores |
| CPU quota | 200% = both threads of core 0 at most |
| CPU / I/O weights | 10 (lower relative priority under contention) |
| Memory high / maximum | 10.5 / 11 GiB for **all** managed containers together |
| Swap | None for the compute slice |
| Tasks | 4096 total |

`compute.slice` is a sibling of `system.slice` and `machine.slice`. Ordinary
host services retain their existing CPU restrictions. Neither Windows' CPU
pinning/RAM nor `machine.slice` is modified. Containers share core 0 with the
host, IRQs and QEMU's emulator/vhost threads; their weight of 10 keeps
networking ahead of them. CPU weights and quotas reduce
contention; they do not guarantee zero gaming impact. Per-process/thread
model-runtime settings are still necessary, and image pulls/disk usage need
monitoring. The memory ceiling is not a reservation or a substitute for checking
host memory before adding workloads. Do not raise it without accounting for
Windows, host services, user sessions, and model cold-start peaks.

## Before activation

Validate without starting containers or changing the machine:

```sh
python3 scripts/check-containers.py
nix build 'path:.#nixosConfigurations.hgd1-gpu1.config.system.build.toplevel' --no-link
```

The `path:.` reference includes new, untracked module files; a plain Git flake
reference omits them until they are staged/tracked. Builds can take substantial
CPU/RAM. Schedule a full build appropriately if gaming is busy.

Deployment requires `jurre`'s sudo password. **Do not blindly switch the whole
working tree:** it contains pre-existing VM changes. Review the activation diff
and preserve the running Windows VM and its definition. A standard full NixOS
switch may also reconcile NixVirt definitions, even with `restart = false`;
that flag prevents a guest restart but is not a promise of no definition changes.
Use the `hgd1-gpu1-containers` deployment target instead. It disables the
NixVirt reconciliation service and suppresses libvirtd restart/reload on change,
so pending VM definitions are not applied. This is still a host NixOS switch,
not a VM operation. NixVirt stays disabled in that generation, including after a
future reboot; use the normal target only when ready to apply VM definitions.
No reboot or gaming VM lifecycle operation is needed for Podman itself.

From the laptop:

```sh
nixos-rebuild switch \
  --flake 'path:/home/jurre/nix-hgd1-gpu1#hgd1-gpu1-containers' \
  --target-host jurre@10.10.20.50 \
  --elevate sudo --ask-elevate-password
```

After an approved activation, check:

```sh
sudo podman info --format '{{.Host.CgroupManager}}'  # systemd
systemctl is-enabled podman.socket                 # disabled
systemctl --user is-enabled podman.socket          # disabled
virsh -c qemu:///system list                        # Windows still running
```

## Adding other services

Laya itself is configured in `modules/laya.nix`; use its dedicated guide rather
than this illustrative container skeleton. For another service, add a module
once its image, command, state paths, health endpoint and authentication are
known. Example shape only (replace the image digest and port; this is not
Laya's actual container contract):

```nix
{ ... }:
{
  virtualisation.oci-containers.containers.laya = {
    image = "ghcr.io/OWNER/IMAGE@sha256:REPLACE_WITH_REAL_DIGEST";
    ports = [ "127.0.0.1:8085:8080" ];
    volumes = [ "/var/lib/compute/laya:/data" ];
    # Match the image's UID/GID and create/chown its state directory explicitly.
    user = "1000:1000";
    extraOptions = [
      "--memory=4g"
      "--memory-swap=4g"
      "--cpus=4"
      "--pids-limit=512"
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
    ];
  };
  systemd.tmpfiles.rules = [
    "d /var/lib/compute/laya 0750 1000 1000 -"
  ];
}
```

Start with **one model instance, one concurrent inference and four inference
threads** (using the application's real settings). The Ryzen supports AVX2;
use a CPU-compatible build, not one requiring AVX-512. Set a real application
health check, with enough startup time for loading, and opt into health-based
restarts only after verifying its behavior. Confirm application data/cache
paths, model cold-start memory, and backup requirements before deployment.

Do not put credentials in Nix strings: those enter the world-readable Nix
store. Use runtime secret files, for example `environmentFiles` supplied through
an established encrypted-secret deployment mechanism.

**Publish to loopback first.** Published container ports can bypass ordinary
host firewall expectations; do not bind `0.0.0.0` and assume the NixOS firewall
makes it private. For development, forward over SSH:

```sh
ssh -L 8085:127.0.0.1:8085 jurre@10.10.20.50
```

Cluster access needs a separate reviewed private route/proxy and authentication;
localhost binding alone deliberately does not provide it. Preserve OPNsense's
USERS/INFRA separation. No GPU toolkit, driver change, or VFIO handoff is needed
for CPU inference.

Verify the actual container payload's cgroup, not only its systemd unit:

```sh
sudo podman inspect laya --format '{{.State.Pid}}'
# Read /proc/<that-pid>/cgroup: its path must be under /compute.slice/.
systemctl show compute.slice -p MemoryCurrent -p MemoryMax -p CPUUsageNSec
sudo podman stats --no-stream
journalctl -u podman-laya -f
```

The parent `/var/lib/compute` is root-owned mode 0750. Bind mounts are prepared
by the rootful service; the non-root container user needs appropriate ownership
on its mounted child directory. Keep model caches outside the image and avoid
automatic image/model pruning so rollbacks remain deliberate.
