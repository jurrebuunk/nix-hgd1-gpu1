#!/usr/bin/env bash
# Deploy for the next boot and reboot into it with modules/boot-guard.nix armed.
# Once SSH works on the new generation, this confirms the boot; otherwise the
# host returns to the generation that was running before, ten minutes after boot.
set -euo pipefail

host=${HOST:-jurre@10.10.20.50}
state=/var/lib/boot-guard
cd "$(dirname "$0")/.."

nixos-rebuild boot --flake .#hgd1-gpu1 \
  --target-host "$host" --build-host "$host" --ask-sudo-password
new=$(ssh "$host" readlink -f /nix/var/nix/profiles/system)
echo "Next boot: $new"

# The new generation's tmpfiles only run at boot, so create the dirs here.
# The reboot may drop the connection (ssh exit 255); anything else failed.
rc=0
ssh -t "$host" "sudo sh -euc '
  install -d -m 0755 $state
  install -d -m 0700 $state/before
  install -d -m 0700 -o jurre -g users $state/confirm
  readlink -f /run/current-system > $state/before/current-system
  rm -f $state/rolled-back
  touch $state/confirm/pending
  echo \"Guard armed; fallback: \$(cat $state/before/current-system)\"
  systemctl reboot
'" || rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 255 ]; then
  echo "Arming the guard failed (exit $rc); not rebooted." >&2
  exit "$rc"
fi

echo "Waiting for $host to boot $new ..."
sleep 30
# Allow for Windows shutting down; the guard counts from boot, not from here.
deadline=$((SECONDS + 900))
until booted=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$host" readlink -f /run/booted-system 2>/dev/null) \
    && [ "$booted" = "$new" ]; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "No SSH on the new generation; the guard will roll back by itself." >&2
    exit 1
  fi
  sleep 10
done

ssh -o BatchMode=yes "$host" "rm $state/confirm/pending; systemctl --failed --no-legend --no-pager"
echo "Confirmed: $host booted $new"
