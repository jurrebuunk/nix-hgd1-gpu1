{ config, lib, pkgs, ... }:

let
  # Unmodified upstream Dockerfile and official laya-serve entry point.
  revision = "e799f059b37deb8ea58a9f3232d0047cbb8915a8";
  source = pkgs.fetchzip {
    url = "https://github.com/NandhaKishorM/laya/archive/${revision}.tar.gz";
    hash = "sha256-dTEncyhT/eYeGvXedF1VAT1headTSfWydk1FmxkJf+g=";
  };
  image = "localhost/laya:upstream-${builtins.substring 0 12 revision}-cpu";
  podman = "${config.virtualisation.podman.package}/bin/podman";
  state = "/var/lib/compute/laya";
in
{
  systemd.tmpfiles.rules = [
    "d ${state} 0750 root root -"
    "d ${state}/cache 0700 10001 10001 -"
    "d ${state}/secrets 0700 root root -"
  ];

  # Provisioned outside Git/Nix by jurre, mode 0600. The official entrypoint
  # reads the mounted file before execing laya-serve. Missing/empty = fail closed.
  systemd.services.laya-api-key = {
    description = "Install Laya's existing API key (never generate/rotate on restart)";
    before = [ "podman-laya.service" ];
    requires = [ "systemd-tmpfiles-setup.service" ];
    after = [ "systemd-tmpfiles-setup.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      UMask = "0077";
    };
    script = ''
      test -s /home/jurre/.local/state/laya/api-key
      install -m 0400 -o 10001 -g 10001 \
        /home/jurre/.local/state/laya/api-key ${state}/secrets/api-key
    '';
  };

  # Build once in the rootful image store. No patched source, custom HTTP
  # wrapper, or external router. Runtime uses the resulting immutable image ID
  # associated with this source-specific tag; never pull it from a registry.
  systemd.services.laya-image = {
    description = "Build the official Laya CPU container at ${revision}";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    before = [ "podman-laya.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Slice = "compute.slice";
      TimeoutStartSec = "1h";
    };
    script = ''
      if ! ${podman} image exists ${image}; then
        ${podman} build \
          --tag ${image} \
          --cgroup-parent=compute.slice \
          --memory=3g --memory-swap=3g \
          --cpu-period=100000 --cpu-quota=200000 \
          --build-arg PYTHON_IMAGE=docker.io/library/python:3.11-slim-trixie \
          --build-arg TORCH_INDEX=cpu \
          --build-arg TORCH_VERSION=2.14.0 \
          --file ${source}/Dockerfile ${source}
      fi
    '';
  };

  virtualisation.oci-containers.containers.laya = {
    inherit image;
    pull = "never";
    cmd = [ "laya-serve" ];
    user = "10001:10001";
    # Bind only the INFRA IP. Host networking avoids port-publication rules
    # bypassing the NixOS firewall and leaves libvirt/VLAN forwarding untouched.
    networks = [ "host" ];
    volumes = [
      "${state}/cache:/home/laya/.cache/huggingface:rw"
      "${state}/secrets/api-key:/run/secrets/laya-api-key:ro"
    ];
    environment = {
      LAYA_HOST = "10.10.20.50";
      LAYA_PORT = "8000";
      LAYA_DEVICE = "cpu";
      LAYA_API_KEY_FILE = "/run/secrets/laya-api-key";
      LAYA_PRELOAD = "1";
      # Warm the short-English and long-context lanes before accepting traffic.
      # Other encoder lanes stay natively available on demand, then resident.
      LAYA_MODELS = "english,vega";
      LAYA_MAX_LOADED = "4";
      LAYA_AUTO_TASK = "1";
      LAYA_IDLE_UNLOAD_SECONDS = "0";
      LAYA_MAX_CONCURRENT = "1";
      LAYA_THREADS = "4";
      OMP_NUM_THREADS = "4";
      MKL_NUM_THREADS = "4";
      OPENBLAS_NUM_THREADS = "4";
      TOKENIZERS_PARALLELISM = "false";
      HF_HOME = "/home/laya/.cache/huggingface";
      # The official Router discovers installed vegaml and auto-routes long
      # text to it. Do not force model=vega or implement length routing here.
      LAYA_MAX_TOKEN_BUDGET = "8192";
      LAYA_MAX_BATCH_TOKENS = "8192";
      CUDA_VISIBLE_DEVICES = "";
      TORCH_DISABLE_NATIVE_JIT = "1";
    };
    extraOptions = [
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
      "--read-only"
      "--tmpfs=/tmp:rw,nosuid,nodev,size=256m"
      "--pids-limit=512"
      "--memory=11g"
      "--memory-swap=11g"
      "--cpus=4"
      "--health-cmd=python -c \"import urllib.request; urllib.request.urlopen('http://10.10.20.50:8000/health', timeout=4)\""
      "--health-interval=30s"
      "--health-timeout=5s"
      "--health-retries=3"
      "--health-start-period=30m"
      "--health-on-failure=kill"
    ];
    podman.sdnotify = "healthy";
  };

  systemd.services.podman-laya = {
    requires = [ "laya-api-key.service" "laya-image.service" ];
    after = [ "laya-api-key.service" "laya-image.service" ];
    serviceConfig.TimeoutStartSec = lib.mkForce "1h";
  };

  # Private INFRA interface only; no public DNS/tunnel, no USERS-side listener.
  networking.firewall.interfaces.br0.allowedTCPPorts = [ 8000 ];
}
