#!/bin/bash
# rollback-auth.sh — undo migrate-auth.sh: login goes back to Paper's AuthMe.
# Run on the HOST as root: sudo bash /opt/minecraft-gateway-backup/rollback-auth.sh
# Lobby accounts registered/changed AFTER the migration are not copied back to AuthMe.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
OPT=/opt/minecraft
CTR=minecraft
GWCFG=$OPT/gateway/config
PLUGINS=/srv/minecraft/plugins
DISABLED=/srv/minecraft/plugins-disabled
BK=$(cat /opt/minecraft-gateway-backup/AUTH_LATEST 2>/dev/null || true)
[[ -n $BK && -d $BK ]] || { echo "no auth migration backup recorded" >&2; exit 1; }

online=$(docker exec "$CTR" /usr/local/sbin/minecraft-rcon list 2>/dev/null \
  | sed 's/.*online://' | tr ',' '\n' | sed 's/^ *//;s/ *$//' \
  | grep -v '^$' | grep -v -x -e bot_7e3a9c -e bot_nether1 || true)
if [[ -n $online && "${1:-}" != "--yes" ]]; then
  echo "real players online: $(echo $online | tr '\n' ' '). Re-run with --yes to roll back anyway." >&2
  exit 1
fi

echo "==> restoring gateway config from $BK (lobby auth removed)"
keep=$BK/accounts-after-migration.json
if [[ -f $GWCFG/plugins/auth/accounts.json ]]; then
  cp -a "$GWCFG/plugins/auth/accounts.json" "$keep"
  echo "saved current lobby accounts to $keep"
fi
rm -rf "$GWCFG"
cp -a "$BK/gateway-config" "$GWCFG"

echo "==> restoring AuthMe jar"
if [[ -f $DISABLED/AuthMe.jar && ! -f $PLUGINS/AuthMe.jar ]]; then
  mv "$DISABLED/AuthMe.jar" "$PLUGINS/AuthMe.jar"
fi
ls -la "$PLUGINS" | grep -i authme || true

# paper-control async fix is kept on purpose (independent; fixes the startup kick).

echo "==> recreating gateway"
cd "$OPT"
docker compose -f compose.yaml up -d --no-build --no-deps --force-recreate gateway

state=$(docker exec "$CTR" supervisorctl status paper 2>/dev/null | awk '{print $2}' || true)
if [[ $state == RUNNING || $state == STARTING ]]; then
  echo "==> restarting Paper so AuthMe loads again"
  docker exec "$CTR" supervisorctl stop afk-azalea >/dev/null 2>&1 || true
  docker exec "$CTR" supervisorctl restart paper
else
  echo "==> Paper is $state; AuthMe loads on next start"
fi
rm -f "$OPT/.auth-migrated"
sleep 5
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'
docker exec "$CTR" supervisorctl status || true
journalctl -t mc-gateway --since "-1min" --no-pager 2>/dev/null | grep -viE "status|ping" | tail -10 || true
echo "Rollback finished."
