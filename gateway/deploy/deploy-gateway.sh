#!/bin/bash
# deploy-gateway.sh — enable the on-demand Minecraft gateway on the Lighthouse.
# Run on the HOST as root:   sudo bash /home/ytang/gateway-staging/deploy-gateway.sh
#
# What it does (Paper is restarted once, about 1-3 minutes of downtime):
#  * loads the gateway image, installs gateway config under /opt/minecraft/gateway
#  * switches compose so public 25565 belongs to the gateway; Paper is mcnet-only
#  * installs container scripts via bind mounts (no image rebuild)
#  * Paper starts on demand for whitelisted names and stops after 5 min without
#    proxied players; AFK bots follow Paper; backups skip if no real login in 24h
# Aborts before touching anything if a real player is online.
set -euo pipefail

STAGE=/home/ytang/gateway-staging
OPT=/opt/minecraft
CTR=minecraft
STAMP=$(date +%Y%m%d-%H%M%S)
BK=/opt/minecraft-gateway-backup/$STAMP

die() { echo "ERROR: $*" >&2; exit 1; }
note() { echo "==> $*"; }

[[ $EUID -eq 0 ]] || die "run with sudo"
[[ -d $STAGE ]] || die "missing $STAGE"
[[ -f $STAGE/images/minecraft-gateway.tar ]] || die "missing gateway image tar"
[[ -f $OPT/compose.yaml ]] || die "missing $OPT/compose.yaml"

players_online() {
  # prints real (non-bot) player names currently online; empty if none or Paper down
  docker exec "$CTR" /usr/local/sbin/minecraft-rcon list 2>/dev/null \
    | sed 's/.*online://' | tr ',' '\n' | sed 's/^ *//;s/ *$//' \
    | grep -v '^$' | grep -v -x -e bot_7e3a9c -e bot_nether1 || true
}

note "preflight"
docker inspect "$CTR" >/dev/null 2>&1 || die "container $CTR not found"
if [[ -f $OPT/.gateway-deployed ]]; then
  die "gateway already deployed (marker $OPT/.gateway-deployed). Use rollback-gateway.sh first if you want to redeploy."
fi
online=$(players_online)
if [[ -n $online ]]; then
  die "real players online: $(echo $online | tr '\n' ' '). Aborting, nothing changed."
fi
echo "no real players online"
avail_mb=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
echo "MemAvailable: ${avail_mb} MiB"
disk_mb=$(df -Pm /opt | awk 'NR==2 {print $4}')
(( disk_mb > 1500 )) || die "less than 1.5 GiB free on /opt"
for f in compose.gateway.yaml minecraft-admin minecraft-backup minecraft-backup-upload \
         minecraft-onedrive-weekly minecraft-recent-login minecraft-paper-control minecraft-ondemand supervisord.conf; do
  [[ -f $STAGE/files/$f ]] || die "missing $STAGE/files/$f"
done
( cd "$STAGE" && sha256sum -c SHA256SUMS --quiet ) || die "staged files failed checksum"

note "backup current state to $BK"
mkdir -p "$BK"
cp -a "$OPT/compose.yaml" "$BK/compose.yaml"
docker inspect "$CTR" --format '{{.Image}}' > "$BK/image-id"
docker tag "$(cat "$BK/image-id")" "local/minecraft-aio:pre-gateway-$STAMP"
echo "$STAMP" > /opt/minecraft-gateway-backup/LATEST
# snapshot the live in-container scripts (for reference)
mkdir -p "$BK/container"
for f in /usr/local/sbin/minecraft-admin /usr/local/sbin/minecraft-backup /usr/local/sbin/minecraft-backup-upload \
         /usr/local/sbin/minecraft-onedrive-weekly /etc/supervisor/supervisord.conf; do
  docker cp "$CTR:$f" "$BK/container/" || true
done

note "load gateway image"
docker load -i "$STAGE/images/minecraft-gateway.tar"
docker image inspect local/minecraft-gateway:1 >/dev/null || die "image local/minecraft-gateway:1 not loaded"

note "install files"
mkdir -p "$OPT/gateway/config" "$OPT/gateway/secret" "$OPT/ondemand"
cp -a "$STAGE/gateway/config/." "$OPT/gateway/config/"
if [[ ! -s $OPT/gateway/secret/crafty.key ]]; then
  ( umask 077; python3 -c 'import secrets,sys; sys.stdout.write(secrets.token_hex(20))' > "$OPT/gateway/secret/crafty.key" )
fi
chmod 700 "$OPT/gateway/secret"
chmod 600 "$OPT/gateway/secret/crafty.key"
key=$(cat "$OPT/gateway/secret/crafty.key")
sed -i "s|^api_key = .*|api_key = \"$key\"|" "$OPT/gateway/config/servers/paper.toml"
grep -q "^api_key = \"$key\"" "$OPT/gateway/config/servers/paper.toml" || die "failed to set api key"
chmod -R a+rX "$OPT/gateway/config"
install -m 0755 "$STAGE/files/minecraft-admin" "$OPT/ondemand/minecraft-admin"
install -m 0755 "$STAGE/files/minecraft-backup" "$OPT/ondemand/minecraft-backup"
install -m 0755 "$STAGE/files/minecraft-backup-upload" "$OPT/ondemand/minecraft-backup-upload"
install -m 0755 "$STAGE/files/minecraft-onedrive-weekly" "$OPT/ondemand/minecraft-onedrive-weekly"
install -m 0755 "$STAGE/files/minecraft-recent-login" "$OPT/ondemand/minecraft-recent-login"
install -m 0755 "$STAGE/files/minecraft-paper-control" "$OPT/ondemand/minecraft-paper-control"
install -m 0755 "$STAGE/files/minecraft-ondemand" "$OPT/ondemand/minecraft-ondemand"
install -m 0644 "$STAGE/files/supervisord.conf" "$OPT/ondemand/supervisord.conf"
cp -a "$STAGE/files/compose.gateway.yaml" "$OPT/compose.yaml"
# keep rollback script next to the backups
install -m 0755 "$STAGE/rollback-gateway.sh" /opt/minecraft-gateway-backup/rollback-gateway.sh

note "re-check players right before restart"
online=$(players_online)
if [[ -n $online ]]; then
  note "players came online; restoring compose and aborting"
  cp -a "$BK/compose.yaml" "$OPT/compose.yaml"
  die "real players online: $(echo $online | tr '\n' ' '). Nothing restarted."
fi

note "recreate Minecraft container and start gateway (Paper downtime starts now)"
cd "$OPT"
if ! docker compose -f compose.yaml up -d --no-build --remove-orphans; then
  echo "compose up failed; rolling back" >&2
  bash /opt/minecraft-gateway-backup/rollback-gateway.sh --yes || true
  exit 1
fi

note "wait for Paper"
ok=no
for _ in $(seq 1 90); do
  if docker exec "$CTR" supervisorctl status paper 2>/dev/null | grep -q RUNNING \
     && docker exec "$CTR" bash -c 'exec 3<>/dev/tcp/127.0.0.1/25565' 2>/dev/null; then
    ok=yes; break
  fi
  sleep 2
done
[[ $ok == yes ]] || echo "WARNING: Paper not ready after 180s; check: docker exec minecraft supervisorctl status"

touch "$OPT/.gateway-deployed"
note "status"
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'
docker exec "$CTR" supervisorctl status || true
echo
echo "Deploy finished. Backup of previous config: $BK"
echo "Rollback: sudo bash /opt/minecraft-gateway-backup/rollback-gateway.sh"
