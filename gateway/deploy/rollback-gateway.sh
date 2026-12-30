#!/bin/bash
# rollback-gateway.sh — undo deploy-gateway.sh. Run on the HOST: sudo bash /opt/minecraft-gateway-backup/rollback-gateway.sh
# Restores the previous compose.yaml and recreates the Minecraft
# container from the pre-gateway image tag. Paper restarts once (about 1-3 min).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
OPT=/opt/minecraft
CTR=minecraft
stamp=$(cat /opt/minecraft-gateway-backup/LATEST 2>/dev/null || true)
[[ -n $stamp ]] || { echo "no deployment backup recorded" >&2; exit 1; }
BK=/opt/minecraft-gateway-backup/$stamp
[[ -f $BK/compose.yaml ]] || { echo "missing $BK/compose.yaml" >&2; exit 1; }

online=$(docker exec "$CTR" /usr/local/sbin/minecraft-rcon list 2>/dev/null \
  | sed 's/.*online://' | tr ',' '\n' | sed 's/^ *//;s/ *$//' \
  | grep -v '^$' | grep -v -x -e bot_7e3a9c -e bot_nether1 || true)
if [[ -n $online && "${1:-}" != "--yes" ]]; then
  echo "real players online: $(echo $online | tr '\n' ' '). Re-run with --yes to roll back anyway." >&2
  exit 1
fi

echo "==> stopping gateway"
docker rm -f mc-gateway >/dev/null 2>&1 || true
echo "==> restoring compose.yaml from $BK"
cp -a "$BK/compose.yaml" "$OPT/compose.yaml"
img=$(cat "$BK/image-id")
docker tag "$img" local/minecraft-aio:2
cd "$OPT"
docker compose -f compose.yaml up -d --no-build --force-recreate minecraft
rm -f "$OPT/.gateway-deployed"
echo "==> waiting for Paper"
for _ in $(seq 1 90); do
  if docker exec "$CTR" bash -c 'exec 3<>/dev/tcp/127.0.0.1/25565' 2>/dev/null; then break; fi
  sleep 2
done
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'
docker exec "$CTR" supervisorctl status || true
echo "Rollback finished. Gateway config left in $OPT/gateway (unused)."
