#!/usr/bin/env python3
"""Evaluate the container policy without building, deploying, or running images."""

import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
flake = json.dumps(f"path:{root}")
expression = f"""
let
  flake = builtins.getFlake {flake};
  host = flake.nixosConfigurations.hgd1-gpu1;
  cfg = host.config;
  deployment = flake.nixosConfigurations.hgd1-gpu1-containers.config;
  baseline = (host.extendModules {{ modules = [ {{
    disabledModules = [
      "${{flake.outPath}}/modules/containers.nix"
      "${{flake.outPath}}/modules/laya.nix"
    ];
  }} ]; }}).config;
  test = (host.extendModules {{ modules = [ {{
    virtualisation.oci-containers.containers.policy-test = {{
      image = "docker.io/library/alpine:3.22";
      ports = [ "127.0.0.1:18080:8080" ];
      extraOptions = [ "--memory=128m" ];
    }};
  }} ]; }}).config;
  invalid = (host.extendModules {{ modules = [ {{
    users.users.jurre.linger = false;
    virtualisation.oci-containers.containers.rootless-test = {{
      image = "docker.io/library/alpine:3.22";
      podman.user = "jurre";
    }};
  }} ]; }}).config;
  vm = c: c.virtualisation.libvirt.connections."qemu:///system".domains;
  hostSlices = c: map (s: c.systemd.slices.${{s}}.sliceConfig)
    [ "system" "user" ];
  exposedInterfaces = c: flake.inputs.nixpkgs.lib.filterAttrs
    (_: v: v.allowedTCPPorts != [] || v.allowedUDPPorts != []
      || v.allowedTCPPortRanges != [] || v.allowedUDPPortRanges != [])
    c.networking.firewall.interfaces;
  failures = c: map (a: a.message)
    (builtins.filter (a: !a.assertion) c.assertions);
in {{
  deploymentGuard = !deployment.systemd.services.nixvirt.enable
    && !deployment.systemd.services.libvirtd.restartIfChanged
    && !deployment.systemd.services.libvirtd.reloadIfChanged
    && !deployment.systemd.services.libvirtd.stopIfChanged;
  deploymentFailures = failures deployment;
  podman = cfg.virtualisation.podman.enable;
  docker = cfg.virtualisation.docker.enable;
  sockets = [ cfg.systemd.sockets.podman.enable
    cfg.systemd.user.sockets.podman.enable ];
  services = builtins.attrNames cfg.virtualisation.oci-containers.containers;
  budget = cfg.systemd.slices.compute.sliceConfig;
  wrapperSlice = test.systemd.services.podman-policy-test.serviceConfig.Slice;
  payloadOptions = test.virtualisation.oci-containers.containers.policy-test.extraOptions;
  script = test.systemd.services.podman-policy-test.script;
  vmUnchanged = vm cfg == vm baseline;
  hostSlicesUnchanged = hostSlices cfg == hostSlices baseline;
  interfacePorts = exposedInterfaces cfg;
  baselineInterfacePorts = exposedInterfaces baseline;
  forwardGuardsUnchanged = cfg.networking.firewall.allowedTCPPorts
    == baseline.networking.firewall.allowedTCPPorts
    && cfg.networking.firewall.extraCommands == baseline.networking.firewall.extraCommands;
  laya = cfg.virtualisation.oci-containers.containers.laya;
  layaUnit = cfg.systemd.services.podman-laya.serviceConfig;
  imageBuildScript = cfg.systemd.services.laya-image.script;
  failures = failures cfg;
  testFailures = failures test;
  invalidFailures = failures invalid;
}}
"""
result = subprocess.run(
    ["nix", "eval", "--impure", "--json", "--expr", expression],
    capture_output=True,
    text=True,
)
if result.stderr:
    print(result.stderr, end="")
if result.returncode:
    raise SystemExit(result.returncode)
config = json.loads(result.stdout)
assert config["deploymentGuard"], "Gaming-safe target must suppress VM reconciliation"
assert not config["deploymentFailures"], config["deploymentFailures"]
assert config["podman"] and not config["docker"]
assert config["sockets"] == [False, False]
assert config["services"] == ["laya"], "Only the requested Laya service should be deployed"
assert config["wrapperSlice"] == "compute.slice"
assert config["payloadOptions"] == ["--memory=128m", "--cgroup-parent=compute.slice"]
assert "--cgroup-parent=compute.slice" in config["script"]
assert config["budget"]["CPUQuota"] == "400%"
assert config["budget"]["AllowedCPUs"] == "1-7 9-15"
assert config["budget"]["MemoryHigh"] == "10752M"
assert config["budget"]["MemoryMax"] == "11G"
assert config["vmUnchanged"], "Container module must not change VM definitions"
assert config["hostSlicesUnchanged"], "Host/user CPU restrictions must remain unchanged"
expected_ports = config["baselineInterfacePorts"]
expected_ports["br0"]["allowedTCPPorts"] = sorted(expected_ports["br0"]["allowedTCPPorts"] + [8000])
assert config["interfacePorts"] == expected_ports, "Only br0 TCP/8000 should be added"
assert config["forwardGuardsUnchanged"], "VLAN forwarding guards must remain unchanged"
laya = config["laya"]
assert laya["cmd"] == ["laya-serve"] and laya["pull"] == "never"
assert "--build-arg PYTHON_IMAGE=docker.io/library/python:3.11-slim-trixie" in config["imageBuildScript"]
assert "--build-arg TORCH_INDEX=cpu" in config["imageBuildScript"]
assert laya["environment"]["LAYA_DEVICE"] == "cpu"
assert laya["environment"]["LAYA_API_KEY_FILE"] == "/run/secrets/laya-api-key"
assert "LAYA_API_KEY" not in laya["environment"], "Key must never enter the Nix store"
assert laya["environment"]["LAYA_MODELS"] == "english,vega"
assert laya["environment"]["LAYA_IDLE_UNLOAD_SECONDS"] == "0"
assert laya["environment"]["LAYA_MAX_LOADED"] == "4"
assert laya["environment"]["LAYA_MAX_CONCURRENT"] == "1"
assert laya["networks"] == ["host"] and laya["ports"] == []
assert laya["environment"]["LAYA_HOST"] == "10.10.20.50"
assert laya["autoStart"] and config["layaUnit"]["Restart"] == "on-failure"
assert config["layaUnit"]["Slice"] == "compute.slice"
assert "--cgroup-parent=compute.slice" in laya["extraOptions"]
assert any("/cache:/home/laya/.cache/huggingface:rw" in v for v in laya["volumes"])
assert not config["failures"], config["failures"]
assert not config["testFailures"], config["testFailures"]
assert any("rootless-test must use rootful Podman" in f for f in config["invalidFailures"])
print("PASS: official laya-serve, CPU-only, secret-file auth, persistent cache, warm native Vega routing")
print("PASS: aggregate payload/wrapper budget, automatic startup/restart, private TCP/8000 only")
print("PASS: gaming VM definitions, host CPU restrictions, and VLAN forwarding guards unchanged")
print("PASS: rootless services rejected rather than silently bypassing the compute budget")
