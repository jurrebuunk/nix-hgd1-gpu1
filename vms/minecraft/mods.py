#!/usr/bin/env python3
"""Pin the server's mods and build the player modpack.

    ./mods.py update          resolve `projects` in mods.json (plus their required
                              dependencies) to the newest release for `minecraft`
                              on Fabric, and write the pinned files back
    ./mods.py mrpack OUT      write a Modrinth modpack (.mrpack) with every mod
                              players need too (side "both" or "client")

mods.json is the single source: guest.nix reads `files` for the server, the
modpack takes the same files, so server and players can't drift apart.
"""
import json
import sys
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODS = HERE / "mods.json"
API = "https://api.modrinth.com/v2"
UA = "nix-hgd1-gpu1-minecraft/1.0"


def get(path, **params):
    query = urllib.parse.urlencode({k: json.dumps(v) for k, v in params.items()})
    req = urllib.request.Request(f"{API}{path}?{query}" if query else f"{API}{path}",
                                 headers={"User-Agent": UA})
    with urllib.request.urlopen(req) as r:
        return json.load(r)


def side(project):
    # Modrinth's own split: "required"/"optional"/"unsupported" per side.
    client = project["client_side"] != "unsupported"
    server = project["server_side"] != "unsupported"
    return "both" if client and server else ("server" if server else "client")


def update(cfg):
    files, seen, queue = [], set(), list(cfg["projects"])
    overrides = cfg.get("sides", {})
    while queue:
        ref = queue.pop(0)
        project = get(f"/project/{ref}")
        if project["id"] in seen:
            continue
        seen.add(project["id"])
        versions = [v for v in get(f"/project/{project['id']}/version",
                                   game_versions=[cfg["minecraft"]], loaders=["fabric"])
                    if v["version_type"] == "release"]
        if not versions:
            sys.exit(f"{project['slug']}: no Fabric release for {cfg['minecraft']}")
        v = versions[0]
        f = next(f for f in v["files"] if f["primary"])
        files.append({
            "slug": project["slug"],
            "version": v["version_number"],
            "side": overrides.get(project["slug"], side(project)),
            "filename": f["filename"],
            "url": f["url"],
            "sha1": f["hashes"]["sha1"],
            "sha512": f["hashes"]["sha512"],
            "size": f["size"],
        })
        queue += [d["project_id"] for d in v["dependencies"]
                  if d["dependency_type"] == "required" and d["project_id"]]
    cfg["files"] = sorted(files, key=lambda f: f["slug"])
    MODS.write_text(json.dumps(cfg, indent=2) + "\n")
    for f in cfg["files"]:
        print(f"{f['slug']:24} {f['version']:28} {f['side']}")


def mrpack(cfg, out):
    index = {
        "formatVersion": 1,
        "game": "minecraft",
        "versionId": cfg["packVersion"],
        "name": cfg["packName"],
        "summary": f"Mods for the server ({cfg['minecraft']}, Fabric). Add your own visual mods freely.",
        "files": [{
            "path": f"mods/{f['filename']}",
            "hashes": {"sha1": f["sha1"], "sha512": f["sha512"]},
            "env": {"client": "required", "server": "unsupported"},
            "downloads": [f["url"]],
            "fileSize": f["size"],
        } for f in cfg["files"] if f["side"] in ("both", "client")],
        "dependencies": {"minecraft": cfg["minecraft"], "fabric-loader": cfg["fabricLoader"]},
    }
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("modrinth.index.json", json.dumps(index, indent=2))
    print(f"wrote {out} ({len(index['files'])} mods)")


if __name__ == "__main__":
    cfg = json.loads(MODS.read_text())
    if sys.argv[1:2] == ["update"]:
        update(cfg)
    elif sys.argv[1:2] == ["mrpack"] and len(sys.argv) == 3:
        mrpack(cfg, sys.argv[2])
    else:
        sys.exit(__doc__)
