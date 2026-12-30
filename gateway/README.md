# On-demand Minecraft gateway (Infrarust 2.0.0-beta.5, patched)

Status: staged, NOT deployed. Deploying recreates the Minecraft container (Paper restarts once).

## What it does
* `mc-gateway` container owns public TCP 25565. The `minecraft` container no longer publishes 25565;
  Paper is reachable only on the `mcnet` Docker network (172.30.0.10).
* A status ping never starts Paper. A login starts Paper only if the name is in Paper's
  `whitelist.json` and is not `bot_7e3a9c` / `bot_nether1`. Other names are kicked with
  "你不在服务器白名单中。" and Paper stays asleep.
* While Paper starts, the player waits in the gateway lobby ("服务器启动中") and is forwarded when ready.
* Paper stops 5 minutes after the last player who came through the gateway leaves.
  The AFK bots connect directly to Paper on 127.0.0.1 inside the container, so they never keep it awake.
* AuthMe stays in Paper. The gateway auth plugin is NOT in the limbo chain (`limbo_handlers = ["server_wake"]`).
* No Velocity forwarding: Paper rejects direct (non-forwarded) connections when Velocity forwarding is on,
  which would lock out the AFK bots. Isolation relies on Paper not being published.

## Container additions (bind-mounted from /opt/minecraft/ondemand, no image rebuild)
* `paper-control`: Crafty-compatible API on 172.30.0.10:8765 (mcnet only), starts/stops supervisord `paper`.
  Key: /opt/minecraft/gateway/secret/crafty.key (generated at deploy, not in git).
* `ondemand`: writes /srv/minecraft/backups/.last-real-login when a real player logs in (from Paper logs,
  bots excluded; refreshed while a real player is online), and makes `afk-azalea` follow Paper.
* Backups (`minecraft-backup` 06:00, `minecraft-backup-upload` 06:40, `minecraft-onedrive-weekly` Sun 03:17)
  skip with exit 0 and log `skipped: no logins in 24h` when no real player logged in within 24h.
  A sleeping Paper is archived as-is and never started. `BACKUP_FORCE=1 minecraft-admin backup` forces a backup.
* `minecraft-admin afk stop` is respected until Paper next stops; `minecraft-admin gateway-status` shows state.

## Build (Debian build machine)
```bash
git clone https://github.com/Shadowner/Infrarust && cd Infrarust && git checkout 7aa83ad
cp ../patches/limbo-commands.rs crates/infrarust-core/src/limbo/commands.rs
git apply ../patches/infrarust-prod.patch
cargo build --release -p infrarust && strip target/release/infrarust
```
Base image `infrarust-lab-runtime:local` = debian:trixie-slim + infrarust user (see lab). The gateway mounts
/etc/ssl/certs because reqwest needs CA certificates at startup.

## Deploy / rollback (user runs on the Lighthouse host)
```bash
sudo bash /home/ytang/gateway-staging/deploy-gateway.sh
sudo bash /opt/minecraft-gateway-backup/rollback-gateway.sh
```

## Post-deploy verification (read-only, from the box)
```bash
ssh -i ~/.ssh/minecraft_tencent ytang@118.89.112.131
# on the host:
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'      # mc-gateway publishes 0.0.0.0:25565; minecraft publishes nothing
# in the container (ssh -i ~/.ssh/mc_container root@172.30.0.10 via the host):
supervisorctl status                                       # paper-control + ondemand RUNNING; afk-azalea follows paper
minecraft-admin gateway-status
tail -n 50 /var/log/minecraft/ondemand.log /var/log/minecraft/paper-control.log
grep -E 'minecraft-backup' /var/log/minecraft/minecraft-backup.log | tail
```
Then from outside: status ping shows the server; a non-whitelisted name is kicked without waking Paper;
a whitelisted player sees "服务器启动中" and gets in; 5 min after the last gateway player leaves, Paper stops
and the AFK bots go offline.
