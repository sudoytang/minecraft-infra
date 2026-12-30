set -euo pipefail
f=/opt/minecraft/gateway/config/plugins/auth/config.toml
cp -a "$f" /opt/minecraft-gateway-backup/auth-20261231-002328/config.toml.before-subtitle
sed -i 's|^reminder_subtitle = .*|reminder_subtitle = "\&7输入 \&f/login <密码>\&7 登录，新玩家用 \&f/register"|' "$f"
grep -n '^reminder_subtitle' "$f"
cd /opt/minecraft && docker compose restart gateway
sleep 3; docker ps --filter name=mc-gateway --format '{{.Names}} {{.Status}}'
