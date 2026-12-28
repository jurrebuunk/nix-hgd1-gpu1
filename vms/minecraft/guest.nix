# The VM's own NixOS: Fabric server from nix-minecraft, mods from mods.json.
{ inputs, lib, pkgs, vm, ... }:

let
  mods = lib.importJSON ./mods.json;
  server = "buunk";
  dataDir = "/var/lib/minecraft";
  socket = "/run/minecraft/${server}.sock";
  backupDir = "/var/lib/minecraft-backups";
  tmux = "${pkgs.tmux}/bin/tmux -S ${socket}";
  serverMods = builtins.filter (f: f.side != "client") mods.files;
  unit = "minecraft-server-${server}.service";
  # The real server listens here; lazymc owns the public port.
  innerPort = vm.port + 1;
  motd = "Survival with friends";

  # lazymc runs this to "start the server" and SIGTERMs it to stop it. It
  # drives the nix-minecraft unit, so the tmux console and backups stay as they are.
  lazymcCommand = pkgs.writeShellScript "minecraft-lazymc-command" ''
    systemctl start ${unit}
    trap 'systemctl stop ${unit}; exit 0' TERM INT
    while systemctl is-active -q ${unit}; do sleep 5 & wait $!; done
  '';
  lazymcConfig = (pkgs.formats.toml { }).generate "lazymc.toml" {
    public = {
      address = "0.0.0.0:${toString vm.port}";
      version = mods.minecraft;
      protocol = 767; # 1.21.1
    };
    server = {
      address = "127.0.0.1:${toString innerPort}";
      directory = "${dataDir}/${server}";
      command = "${lazymcCommand}";
      freeze_process = false;
      wake_on_start = false; # a deploy or VM boot leaves it asleep
      wake_on_crash = false;
      start_timeout = 300;
      stop_timeout = 150;
    };
    time = {
      sleep_after = 600; # 10 minutes with nobody online
      minimum_online_time = 300;
    };
    motd = {
      sleeping = "${motd}\n§7Asleep: join to wake it up (takes about a minute)";
      starting = "${motd}\n§eStarting up, join again in a minute";
      stopping = "${motd}\n§7Going to sleep...";
      from_server = false;
    };
    join = {
      methods = [ "hold" "kick" ];
      hold.timeout = 25;
      kick = {
        starting = "The server is starting. Join again in a minute!";
        stopping = "The server is going to sleep. Join again in a few seconds to wake it up.";
      };
    };
    rcon.enabled = false;
    advanced.rewrite_server_properties = false; # nix writes server.properties
    config.version = pkgs.lazymc.version;
  };
in
{
  imports = [ inputs.nix-minecraft.nixosModules.minecraft-servers ];

  microvm = {
    hypervisor = "qemu";
    vcpu = vm.vcpu;
    mem = vm.memMB;
    interfaces = [
      {
        type = "tap";
        id = vm.tap;
        mac = vm.mac;
        tap.vhost = true;
      }
    ];
    # Read-only host store; only /var/lib persists, on the host's NVMe.
    shares = [
      {
        source = "/nix/store";
        mountPoint = "/nix/.ro-store";
        tag = "ro-store";
        proto = "virtiofs";
        readOnly = true;
      }
    ];
    volumes = [
      {
        image = "var-lib.img";
        mountPoint = "/var/lib";
        size = vm.diskGB * 1024;
        fsType = "ext4";
      }
    ];
  };

  networking = {
    hostName = vm.name;
    domain = vm.domain;
    useDHCP = false;
    useNetworkd = true;
    nameservers = [ vm.gateway ];
    timeServers = [ vm.gateway ];
    firewall.allowedTCPPorts = [ 22 vm.port ];
    # Plasmo Voice: voice over UDP on the game port.
    firewall.allowedUDPPorts = [ vm.port ];
  };
  systemd.network = {
    enable = true;
    links."10-lan" = {
      matchConfig.MACAddress = vm.mac;
      linkConfig.Name = "lan";
    };
    networks."20-lan" = {
      matchConfig.Name = "lan";
      address = [ "${vm.address}/${toString vm.prefixLength}" ];
      gateway = [ vm.gateway ];
      dns = [ vm.gateway ];
      networkConfig = {
        IPv6AcceptRA = false;
        LinkLocalAddressing = "no";
      };
    };
  };
  services.timesyncd.enable = true;
  services.journald.settings.Journal.SystemMaxUse = "128M";

  # Key-only SSH for me; the host key persists on the /var/lib volume.
  users = {
    mutableUsers = false;
    users.jurre = {
      isNormalUser = true;
      extraGroups = [ "wheel" "minecraft" ];
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDfML1tz4bMJ7uAoIS5Hhd3cTE95X5QdaEJ8hR/1gWnE jurre@b302.nl"
      ];
    };
  };
  security.sudo.wheelNeedsPassword = false;
  services.openssh = {
    enable = true;
    hostKeys = [
      {
        path = "/var/lib/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  environment.systemPackages = [ pkgs.tmux ];

  services.minecraft-servers = {
    enable = true;
    eula = true;
    inherit dataDir;
    servers.${server} = {
      enable = true;
      autoStart = false; # lazymc starts it when someone joins
      # Plasmo Voice keeps UDP on the public port (its default would be innerPort).
      extraStartPre = ''
        f=config/plasmovoice/server/config.toml
        if [ -f "$f" ]; then
          ${pkgs.gnused}/bin/sed -i '/^\[host\]/,/^\[/ s/^port = .*/port = ${toString vm.port}/' "$f"
        fi
      '';
      package = inputs.nix-minecraft.legacyPackages.${pkgs.stdenv.hostPlatform.system}.fabricServers."fabric-${
        lib.replaceStrings [ "." ] [ "_" ] mods.minecraft
      }".override { loaderVersion = mods.fabricLoader; };
      jvmOpts = "-Xms2G -Xmx${vm.heap} -XX:+UseG1GC -XX:MaxGCPauseMillis=100";
      serverProperties = {
        # Only lazymc talks to it; players connect to lazymc on vm.port.
        server-ip = "127.0.0.1";
        server-port = innerPort;
        inherit motd;
        difficulty = "normal";
        max-players = 10;
        view-distance = 10;
        simulation-distance = 8;
        spawn-protection = 0;
        online-mode = true;
        # Only people WARP lets through reach the server at all. Turn this on
        # and fill `whitelist` below when you want names on top of that.
        white-list = false;
      };
      # whitelist = { name = "uuid"; };
      symlinks."mods" = pkgs.linkFarm "minecraft-mods" (
        map (f: {
          name = f.filename;
          path = pkgs.fetchurl {
            inherit (f) url sha512;
            name = lib.strings.sanitizeDerivationName f.filename;
          };
        }) serverMods
        # Our own server-only mods (source in buunk-mc-bot): worldscout samples
        # biomes/heights for maps without generating chunks.
        ++ map (name: {
          inherit name;
          path = ./local-mods + "/${name}";
        }) (builtins.attrNames (builtins.readDir ./local-mods))
      );
    };
  };

  # Sleep when empty, wake on join: lazymc answers on the game port, shows
  # "asleep" in the server list and starts the server when someone joins.
  systemd.services.minecraft-lazymc = {
    description = "lazymc: start Minecraft on join, stop it when empty";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.systemd ];
    serviceConfig = {
      ExecStart = "${pkgs.lazymc}/bin/lazymc start --config ${lazymcConfig}";
      ExecStopPost = "${pkgs.systemd}/bin/systemctl stop ${unit}";
      User = "minecraft";
      Group = "minecraft";
      WorkingDirectory = "${dataDir}/${server}";
      Restart = "on-failure";
    };
  };
  # lazymc (user minecraft) may start and stop only the server unit.
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "${unit}" &&
          subject.user == "minecraft") {
        return polkit.Result.YES;
      }
    });
  '';

  # Nightly copy of the world, 7 days kept, on the same volume. Off-box
  # copies: see the repo issue.
  systemd.tmpfiles.rules = [ "d ${backupDir} 0750 minecraft minecraft -" ];
  systemd.services.minecraft-backup = {
    description = "Back up the Minecraft world";
    after = [ "minecraft-server-${server}.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "minecraft";
      Group = "minecraft";
    };
    path = [ pkgs.gnutar pkgs.zstd pkgs.findutils pkgs.coreutils ];
    script = ''
      say() { ${tmux} send-keys "$1" Enter 2>/dev/null || true; }
      trap 'say "save-on"' EXIT
      say "save-off"
      say "save-all flush"
      sleep 15
      tar --zstd -cf ${backupDir}/${server}-$(date +%F).tar.zst -C ${dataDir}/${server} world
      find ${backupDir} -name '${server}-*.tar.zst' -mtime +7 -delete
    '';
  };
  systemd.timers.minecraft-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 05:00:00";
      Persistent = true;
    };
  };

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  system.stateVersion = "26.11";
}
