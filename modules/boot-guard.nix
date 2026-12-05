# Safety net for reboots into an untested generation; inert unless armed.
# scripts/safe-reboot.sh records /run/current-system in before/current-system
# (root-only) and creates confirm/pending. If the host isn't confirmed within
# ten minutes of boot (the script deletes pending over SSH), the saved
# generation becomes the boot default and the host reboots into it.
{ config, pkgs, ... }:
let
  state = "/var/lib/boot-guard";
in
{
  systemd.tmpfiles.rules = [
    "d ${state} 0755 root root -"
    "d ${state}/before 0700 root root -"
    # jurre confirms without sudo, so an unattended reboot needs no password.
    "d ${state}/confirm 0700 jurre users -"
  ];

  systemd.timers.boot-guard = {
    description = "Roll back an unconfirmed boot after ten minutes";
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionPathExists = "${state}/confirm/pending";
    timerConfig = {
      OnBootSec = "10min";
      AccuracySec = "1s";
      Unit = "boot-guard.service";
    };
  };

  systemd.services.boot-guard = {
    description = "Restore the pre-reboot generation and reboot";
    unitConfig.ConditionPathExists = "${state}/confirm/pending";
    serviceConfig.Type = "oneshot";
    path = [ config.nix.package pkgs.systemd pkgs.coreutils ];
    script = ''
      set -eu
      old=$(head -n 1 ${state}/before/current-system)
      case "$old" in
        /nix/store/*-nixos-system-*) ;;
        *) echo "Invalid saved system path" >&2; exit 1 ;;
      esac
      test -x "$old/bin/switch-to-configuration"
      echo "Boot not confirmed; restoring $old"
      nix-env --profile /nix/var/nix/profiles/system --set "$old"
      "$old/bin/switch-to-configuration" boot
      rm ${state}/confirm/pending
      touch ${state}/rolled-back
      systemctl reboot
    '';
  };
}
