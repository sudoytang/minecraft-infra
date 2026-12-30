#!/bin/bash
# migrate-auth.sh — move player login from Paper's AuthMe to the gateway lobby (/login, /register).
# Run on the HOST as root:
#   sudo bash /home/ytang/auth-migration/migrate-auth.sh
# Aborts before changing anything if a real (non-bot) player is online.
# If Paper is running it is restarted once so AuthMe unloads; if it is sleeping it stays sleeping.
set -euo pipefail

STAGE=/home/ytang/auth-migration
OPT=/opt/minecraft
CTR=minecraft
GWCFG=$OPT/gateway/config
PLUGINS=/srv/minecraft/plugins
DISABLED=/srv/minecraft/plugins-disabled
PC=$OPT/ondemand/minecraft-paper-control
STAMP=$(date +%Y%m%d-%H%M%S)
BK=/opt/minecraft-gateway-backup/auth-$STAMP

die() { echo "ERROR: $*" >&2; exit 1; }
note() { echo "==> $*"; }

[[ $EUID -eq 0 ]] || die "run with sudo"
for f in convert-authme.py minecraft-paper-control.new gateway/config/plugins/auth/config.toml \
         gateway/config/plugins/auth/blocked_passwords.txt rollback-auth.sh SHA256SUMS; do
  [[ -f $STAGE/$f ]] || die "missing $STAGE/$f"
done
( cd "$STAGE" && sha256sum -c SHA256SUMS --quiet ) || die "staged files failed checksum"
[[ -f $OPT/.gateway-deployed ]] || die "gateway is not deployed ($OPT/.gateway-deployed missing)"
[[ -f $GWCFG/servers/paper.toml ]] || die "missing $GWCFG/servers/paper.toml"
[[ -f $PLUGINS/AuthMe/authme.db ]] || die "AuthMe database not found"

paper_state() { docker exec "$CTR" supervisorctl status paper 2>/dev/null | awk '{print $2}' || true; }

players_online() {
  # real (non-bot) player names currently online; empty if none or Paper down
  docker exec "$CTR" /usr/local/sbin/minecraft-rcon list 2>/dev/null \
    | sed 's/.*online://' | tr ',' '\n' | sed 's/^ *//;s/ *$//' \
    | grep -v '^$' | grep -v -x -e bot_7e3a9c -e bot_nether1 || true
}

note "preflight"
docker inspect "$CTR" >/dev/null 2>&1 || die "container $CTR not found"
online=$(players_online)
if [[ -n $online ]]; then
  die "real players online: $(echo $online | tr '\n' ' '). Aborting, nothing changed."
fi
echo "no real players online; Paper is $(paper_state)"
if [[ -f $OPT/.auth-migrated ]]; then
  echo "note: $OPT/.auth-migrated exists; re-running (idempotent, existing lobby accounts are kept)"
fi

note "backup to $BK"
mkdir -p "$BK"
chmod 700 "$BK"
cp -a "$OPT/compose.yaml" "$BK/compose.yaml"
cp -a "$GWCFG" "$BK/gateway-config"
cp -a "$PC" "$BK/minecraft-paper-control"
mkdir -p "$BK/authme"
if [[ -f $PLUGINS/AuthMe.jar ]]; then cp -a "$PLUGINS/AuthMe.jar" "$BK/authme/"; fi
if [[ -d $PLUGINS/AuthMe ]]; then cp -a "$PLUGINS/AuthMe" "$BK/authme/AuthMe-data"; fi
python3 - "$PLUGINS/AuthMe/authme.db" "$BK/authme/authme-snapshot.db" <<'PY'
import sqlite3, sys
src = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
dst.close(); src.close()
PY
chmod 600 "$BK/authme/authme-snapshot.db"
echo "$BK" > /opt/minecraft-gateway-backup/AUTH_LATEST
install -m 0755 "$STAGE/rollback-auth.sh" /opt/minecraft-gateway-backup/rollback-auth.sh

note "paper-control: answer start_server immediately"
if grep -q "_bg_start" "$PC"; then
  echo "already patched"
else
  cat "$STAGE/minecraft-paper-control.new" > "$PC"   # in place: keeps the bind-mounted inode
fi
docker exec "$CTR" python3 -m py_compile /usr/local/bin/minecraft-paper-control
docker exec "$CTR" grep -q "_bg_start" /usr/local/bin/minecraft-paper-control || die "paper-control patch not visible in container"
docker exec "$CTR" supervisorctl restart paper-control

note "gateway auth config + converted accounts"
install -d -m 0755 "$GWCFG/plugins/auth"
install -m 0644 "$STAGE/gateway/config/plugins/auth/config.toml" "$GWCFG/plugins/auth/config.toml"
install -m 0644 "$STAGE/gateway/config/plugins/auth/blocked_passwords.txt" "$GWCFG/plugins/auth/blocked_passwords.txt"
python3 "$STAGE/convert-authme.py" "$BK/authme/authme-snapshot.db" "$GWCFG/plugins/auth/accounts.json" --merge
sed -i 's/^limbo_handlers = .*/limbo_handlers = ["auth", "server_wake"]/' "$GWCFG/servers/paper.toml"
grep -q '^limbo_handlers = \["auth", "server_wake"\]' "$GWCFG/servers/paper.toml" || die "failed to set limbo_handlers"
# gateway runs as root without DAC_OVERRIDE: everything under config must be owned by root
chown -R root:root "$GWCFG"
find "$GWCFG" -type d -exec chmod 755 {} +
chmod 600 "$GWCFG/plugins/auth/accounts.json"

note "disable AuthMe in Paper (jar moved out, data kept)"
mkdir -p "$DISABLED"
if [[ -f $PLUGINS/AuthMe.jar ]]; then
  mv "$PLUGINS/AuthMe.jar" "$DISABLED/AuthMe.jar"
fi
ls -la "$DISABLED"

online=$(players_online)
if [[ -n $online ]]; then
  die "real players came online: $(echo $online | tr '\n' ' '). AuthMe jar moved and config prepared, but nothing restarted. Re-run when empty (backup $BK)."
fi

state=$(paper_state)
if [[ $state == RUNNING || $state == STARTING ]]; then
  note "Paper is $state: restarting Paper so AuthMe unloads"
  docker exec "$CTR" supervisorctl stop afk-azalea >/dev/null 2>&1 || true
  docker exec "$CTR" supervisorctl restart paper
else
  note "Paper is $state: leaving it sleeping (AuthMe will be absent on next start)"
fi

note "recreate gateway container"
cd "$OPT"
docker compose -f compose.yaml up -d --no-build --no-deps --force-recreate gateway
sleep 6

touch "$OPT/.auth-migrated"
note "verification"
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'
docker exec "$CTR" supervisorctl status || true
echo "-- gateway log --"
journalctl -t mc-gateway --since "-2min" --no-pager 2>/dev/null | grep -viE "status|ping" | tail -20 || true
echo "-- accounts --"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d), "accounts:", ", ".join(a["username"] for a in d))' "$GWCFG/plugins/auth/accounts.json"
ls -la "$GWCFG/plugins" "$GWCFG/plugins/auth"
echo "-- AuthMe jar in plugins? --"
if ls "$PLUGINS"/AuthMe*.jar >/dev/null 2>&1; then echo "WARNING: AuthMe jar still in plugins"; else echo "AuthMe jar not in plugins"; fi
state=$(paper_state)
if [[ $state == RUNNING ]]; then
  for _ in $(seq 1 30); do
    if docker exec "$CTR" bash -c 'exec 3<>/dev/tcp/127.0.0.1/25565' 2>/dev/null; then break; fi
    sleep 2
  done
  docker exec "$CTR" sh -c 'grep -iE "authme|plugins \(" /srv/minecraft/logs/latest.log | tail -5' || true
fi
echo
echo "Migration finished. Backup: $BK"
echo "Rollback: sudo bash /opt/minecraft-gateway-backup/rollback-auth.sh"
