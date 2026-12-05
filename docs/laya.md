# Official Laya CPU server

## Implementation

`modules/laya.nix` builds the **unmodified upstream Dockerfile** from
[NandhaKishorM/laya](https://github.com/NandhaKishorM/laya), commit
`e799f059b37deb8ea58a9f3232d0047cbb8915a8`, using its CPU PyTorch 2.14.0 build.
The server process is the official `laya-serve`; there is no custom HTTP adapter,
OpenAI compatibility layer, or model-routing wrapper. Vega (`vegaml`) is a core
upstream dependency. The build downloads Python dependencies; the source commit
is pinned, but upstream's dependency ranges and base image tag are not a full
reproducible dependency lock. Keep the built image for rollback and record its
image ID/package versions when accepting deployment.

## Native routing and residency

- `LAYA_DEVICE=cpu`, two inference threads (host core 0), one admitted request at a time.
- `LAYA_PRELOAD=1`, `LAYA_MODELS=english,vega`: warm both tested lanes before HTTP startup.
- Native Router automatically chooses encoder / Vega based on the request.
  Requests must **omit `model`** to leave that choice automatic.
- `LAYA_AUTO_TASK=1` also enables upstream's exact-question-ID workflow detection.
- `LAYA_MAX_LOADED=4`, `LAYA_IDLE_UNLOAD_SECONDS=0`: no idle unloading and room
  for the two other encoder lanes if explicitly/natively reached later.
- Only English and Vega preload. Loading multilingual / typed-decisions too is
  additional memory, not free capacity. The 11 GiB compute ceiling is sized for
  English + Vega with one long-context request (8 GiB stalled in reclaim); measure
  before serving more lanes or larger contexts. The host has no headroom beyond it.
- HF cache persists at `/var/lib/compute/laya/cache`, mounted at the image's
  `/home/laya/.cache/huggingface`, owned by upstream UID/GID 10001.
- Native long-state routing starts above an **estimated** 8192 tokens. The
  official HTTP surface separately limits states to **50,000 characters**.
  Do not advertise the SDK's full 73k-token context as this HTTP endpoint's
  supported input limit. `LAYA_MAX_TOKEN_BUDGET=8192` limits encoder budget
  overrides; the Vega lane uses its own long-context reader.

## Network and authentication

Planned/live after successful activation and validation:

- Base URL: `http://10.10.20.50:8000`
- Decision endpoint: `POST /v1/systemone`
- Native routing inspection: `POST /v1/route`
- Liveness: `GET /health`; anonymous callers see status only.
- Authentication: `Authorization: Bearer <API key>`.
- Native model aliases: omit `model` for auto; `english`, `multilingual`,
  `typed-decisions`, or `vega` force a lane. Vega's checkpoint source is
  `nandakishorm/vega-U` (default 0.8B reader).

The server binds the private INFRA IP only, using host networking so container
port-publication rules cannot bypass the host firewall. Only `br0` TCP/8000 is
opened; existing OPNsense VLAN policy remains authoritative. Nothing is
published through public DNS or a Cloudflare public tunnel. This is HTTP on a
private network, not end-to-end TLS: use an SSH tunnel or a separately reviewed
TLS setup for untrusted network paths. Authentication does not encrypt payloads.

The generated 256-bit key is stored mode 0600 at
`/home/jurre/.local/state/laya/api-key`, **outside the repository and Nix store**.
A root systemd provisioning service copies it to a read-only mount owned by UID
10001. A missing/empty source file fails startup; service restarts never rotate
it. Read it when configuring a native client:

```sh
ssh jurre@10.10.20.50 'cat ~/.local/state/laya/api-key; echo'
```

Back up this credential through the existing secure secret process; cache
persistence is not a backup. Rotation requires replacing the source key,
restarting `laya-api-key.service`, then restarting `podman-laya.service` and
updating clients together. Never paste the key into Nix, shell history, Git,
a build argument, or an issue.

## Bifrost

Laya is not an OpenAI chat provider, but it speaks Jev's `/v1/systemone`, which
is what Bifrost's native decision-model provider (`typesafe`) uses. In
[hgd1-bifrost](https://github.com/jurrebuunk/hgd1-bifrost) the `typesafe`
provider has a key `laya-local` with base URL `http://10.10.20.50:8000`, this
server's API key and allowed model `auto`. Callers use `POST /v1/decisions`
with model `typesafe/auto`; Laya ignores the name and routes on its own.

The path needs three openings: Bifrost's `egress-laya` NetworkPolicy, the
OPNsense rule "HGD1: K8S to hgd1-gpu1 Laya API for Bifrost" (K8S net to
`10.10.20.50:8000`), and this host's firewall on `br0`.

Bifrost's `/v1/decisions` does not forward `max_len`, so requests are read
with Laya's default 1,536-token window
([hgd1-bifrost#1](https://github.com/jurrebuunk/hgd1-bifrost/issues/1)).
Measured on this CPU, directly with `max_len=8192`: 736 state tokens 6.2 s,
2,780 tokens 27.6 s, 5,492 tokens 60 s. Inputs past ~8k tokens route to Vega
(37k characters took ~206 s).

## Activation and acceptance

The gaming VM is not stopped, redefined, resized, or rebooted. Use the existing
VM-preserving target (NixVirt reconciliation disabled, libvirtd restart/reload
suppressed), and build remotely to avoid unsigned closure-copy failures:

```sh
nixos-rebuild switch \
  --flake 'path:/home/jurre/nix-hgd1-gpu1#hgd1-gpu1-containers' \
  --build-host jurre@10.10.20.50 \
  --target-host jurre@10.10.20.50 \
  --max-jobs 1 --cores 2 \
  --elevate sudo --ask-elevate-password
```

Activation first builds the upstream image into rootful Podman's image store,
then preloads/downloads models. Both may take several minutes. It requires the
operator's sudo password, which the assistant cannot supply.

Validation without deployment:

```sh
python3 scripts/check-containers.py
nix build 'path:.#nixosConfigurations.hgd1-gpu1-containers.config.system.build.toplevel' --no-link
```

After activation, run the real HTTP acceptance test (it reads the key over SSH
into memory and never prints it):

```sh
python3 scripts/test-laya.py
```

It checks missing/wrong-key 401 responses, protected health details, CPU devices,
preloaded English/Vega, short English inference, a >8192-reader-token long
inference, native routing without `model` overrides, no reported truncation,
and resident lanes after switching back to a short call. Results include actual
latencies and model-returned decisions, not assumed benchmark timings. A
failure is not acceptance; investigate rather than claiming success.

Operational checks:

```sh
ssh jurre@10.10.20.50 'systemctl status laya-image podman-laya --no-pager'
ssh jurre@10.10.20.50 'journalctl -u laya-image -u podman-laya -n 100 --no-pager'
ssh jurre@10.10.20.50 'virsh -c qemu:///system list'
```

With sudo on the server, inspect `podman stats --no-stream`, the payload PID's
`/proc/PID/cgroup` (must be below `/compute.slice/`), and the actual image ID and
installed `laya`, `vegaml`, and torch versions. Test container restart and cache
reuse explicitly before relying on restart persistence. Automatic startup is
provided by `podman-laya.service` and dependencies; systemd restarts failed
containers, and Podman's native health check kills an unhealthy container so
systemd can restart it. No reboot is needed to validate a container restart.

**Status must be established live.** Configuration evaluation/build does not
establish that the image built, models loaded, API authenticated, inference
succeeded, or Bifrost can consume the protocol.
