# Minecraft server (temporary)

Minecraft 1.21.1 on Fabric with the player pack *buunk Minecraft* (`mods.json`):
Vanilla Backport (Pale Garden, Creaking, Happy Ghast, mob variants, bundles),
Nature's Spirit + Lithostitched (world generation), Naturalist (animals),
Plasmo Voice (proximity voice chat, UDP on the game port), Musket Mod,
Xaero's Minimap and World Map, JEI (recipes), Subtle Effects, Lithium and
FerriteCore; Sodium, Iris, Better Clouds and Talking Heads are client-only. It runs in its own NixOS microVM on `hgd1-gpu1`, so the host stays
clean, and everything about it is in this folder.

| | |
| --- | --- |
| Address for players | `mc.buunk.org` (WARP only) |
| VM | `hgd1-minecraft`, `10.10.20.51` on `br0`, 2 vCPU on host core 0, 6 GiB (4 GiB Java heap), 40 GiB disk |
| Data | `/var/lib/microvms/minecraft/var-lib.img` on the host; inside: `/var/lib/minecraft/buunk` |
| Sleep | lazymc on `:25565`: the server is off until someone joins, stops after 10 min empty |
| Backups | Nightly at 05:00 inside the VM, `/var/lib/minecraft-backups`, 7 days |

## How players get in

```
Player (WARP) → Cloudflare Gateway → tunnel hgd1-internal (k3s) → 10.10.20.51:25565
```

Adding a player:

1. In Keycloak's admin console, create an account for them and put it in
   **`players`** (Minecraft only: no app, no Cloudreve, not the site), or
   `friends`/`family`. Those groups carry the role `cloudflare-zero-trust/minecraft`,
   and that role is the only thing Cloudflare checks: who plays is decided in
   Keycloak (`hgd1-k8s` `platform/keycloak-realm/hgd1.yaml`), not in Cloudflare.
2. They install the **Cloudflare One** client (formerly WARP), choose *Log in
   with Zero Trust*, enter team **`buunk`**, and sign in with **buunk (Keycloak)**.
3. They import the modpack (below) into the Modrinth App or Prism Launcher,
   start it, and add the server **`mc.buunk.org`**.

`players` and `friends` only reach the Minecraft server through WARP: not other
internal apps and not the site. A group change counts after they sign in to WARP again. To
remove someone: take them out of the group and revoke their device in Zero
Trust → Devices.

## Modpack for players

```sh
./mods.py import pack.mrpack            # someone's export from Modrinth App/Prism
./mods.py mrpack buunk-minecraft.mrpack # the pack to hand out
```

Send them that file. It holds the mods the server has (it downloads them from
Modrinth with pinned hashes). Visual mods (Sodium, Iris, shaders) are up to each
player and don't need the server.

## Sleep and wake

To save power and noise, the server only runs while it's used. **lazymc**
(`minecraft-lazymc`) answers on port 25565 and shows *Asleep: join to wake it
up* in the server list. The first join starts the server: that player sees
*starting* and joins again after about a minute. After 10 minutes with nobody
online, lazymc stops the server again. The real server listens on
`127.0.0.1:25566` and Plasmo Voice keeps UDP 25565. Timings are in `guest.nix`
(`sleep_after`). For it to run all the time: `sudo systemctl start
minecraft-server-buunk`. lazymc still stops it after 10 minutes empty, so stop
`minecraft-lazymc` first.

## Daily use

```sh
ssh jurre@10.10.20.51                              # needs WARP on vnet hgd1-admin
tmux -S /run/minecraft/buunk.sock attach           # console; Ctrl+b d to leave
sudo systemctl start minecraft-server-buunk        # wake it without joining
sudo systemctl stop minecraft-server-buunk         # put it to sleep now
sudo systemctl start minecraft-backup              # backup now
```

From the host: `sudo systemctl restart microvm@minecraft` restarts the VM.

## Changing mods or settings

1. Add the Modrinth slug to `projects` in `mods.json` (required dependencies
   come along automatically), then `./mods.py update`.
2. Bump `packVersion` and send players the new `.mrpack`.
3. Deploy gpu1 (README in the repo root). The VM restarts with the change.

Server settings (`serverProperties`, the whitelist) are in `guest.nix`. To use a
whitelist: set `white-list = true` and fill `whitelist = { name = "uuid"; }`.

## worldscout (maps)

`local-mods/worldscout-*.jar` is our own server-only mod (source:
`~/repos/buunk-mc-bot/worldscout`). In the console (op only):

- `worldscout map <radius> <step> [x z]`: biome and surface height on a grid,
  sampled from the world generator without generating chunks, on a
  low-priority thread
- `worldscout biomeinfo`: per biome the placed features (trees, ores, rocks),
  spawns and colours

Output: `/var/lib/minecraft/buunk/worldscout/*.json`.

## Performance

The VM shares host core 0 with Laya and host services, and never uses the gaming
VM's cores. If the server lags: give the gaming VM 6 cores in
`configs/vms/win11-gaming.nix` and set `AllowedCPUs` in `default.nix` to the
freed core (for example `"7 15"`).

## Removing it

1. Here: delete `vms/minecraft/`, the `./vms/minecraft` line and the inputs
   `microvm` and `nix-minecraft` in `flake.nix`, and `nix flake lock`. Optionally
   put `memoryGiB` back to 48 in `configs/vms/win11-gaming.nix`.
2. Deploy, then on the host: `sudo rm -rf /var/lib/microvms/minecraft`
   (copy the world out first if you want to keep it).
3. `hgd1-k8s`: delete `infrastructure/cloudflared-internal/egress-minecraft.yaml`
   (and its line in that `kustomization.yaml`), the `minecraft.server` key in
   `infrastructure/coredns/coredns-custom.yaml`, and in
   `platform/keycloak-realm/hgd1.yaml` the client role `minecraft` (and the
   `warp` role of `friends` if they no longer need WARP).
4. Cloudflare Zero Trust: delete the hostname route `mc.buunk.org` and the
   Gateway rule *hgd1-internal: allow Keycloak role minecraft to Minecraft*.
5. Keycloak: the group `players` (and its accounts) in the realm / admin console.
6. OPNsense: delete the K8S rule *HGD1: K8S to hgd1-gpu1 Minecraft VM*
   (and its row in `hgd1-network` docs/reference/firewall.md).
