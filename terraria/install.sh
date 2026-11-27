#!/usr/bin/env bash
# Install or refresh the Terraria compose stack on this host.
# Requires root. Does not touch /opt/minecraft or the Paper container.
#
# Usage (on the CVM/Lighthouse host):
#   sudo ./install.sh
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

SRC=$(cd "$(dirname "$0")" && pwd)
DEST=/opt/terraria

if [[ "$SRC" == /opt/minecraft || "$SRC" == /opt/minecraft/* ]]; then
  echo "Refusing to run from /opt/minecraft" >&2
  exit 1
fi
if [[ "$DEST" == /opt/minecraft || "$DEST" == /opt/minecraft/* ]]; then
  echo "Refusing destination under /opt/minecraft" >&2
  exit 1
fi

echo "This host has limited RAM (Paper already reserves up to 3.2G of ~3.6G)."
echo "Terraria will be capped at 768M RAM / 1G RAM+swap and 0.5 CPU."
echo "Paper may swap if its heap grows toward -Xmx2560M at the same time."

install -d -m 0755 \
  "$DEST" \
  "$DEST/data/worlds" \
  "$DEST/data/config" \
  "$DEST/data/logs"

install -m 0644 "$SRC/compose.yaml" "$DEST/compose.yaml"
install -m 0644 "$SRC/terraria.service" /etc/systemd/system/terraria.service

# Do not overwrite a live serverconfig the operator may have edited.
if [[ ! -f "$DEST/data/config/serverconfig.txt" ]]; then
  install -m 0644 "$SRC/serverconfig.txt" "$DEST/data/config/serverconfig.txt"
fi
if [[ ! -f "$DEST/data/config/banlist.txt" ]]; then
  touch "$DEST/data/config/banlist.txt"
  chmod 0644 "$DEST/data/config/banlist.txt"
fi

if command -v ufw >/dev/null 2>&1; then
  ufw allow 7777/tcp comment 'Terraria' || true
  ufw allow 7777/udp comment 'Terraria' || true
  ufw status numbered || true
else
  echo "ufw not found; skip host firewall rules"
fi

# Pull and start only the Terraria compose file.
docker compose -f "$DEST/compose.yaml" --project-directory "$DEST" pull
docker compose -f "$DEST/compose.yaml" --project-directory "$DEST" up -d

systemctl daemon-reload
systemctl enable terraria.service
# The unit is already up via compose; mark it enabled for reboot.
# Do not systemctl start if compose already brought the container up.

echo
docker compose -f "$DEST/compose.yaml" --project-directory "$DEST" ps
echo
echo "Terraria should listen on TCP/UDP 7777. Also open 7777 TCP+UDP"
echo "in the Tencent Lighthouse firewall (console), or public clients"
echo "will still be blocked. Host OS firewall alone is not enough."
echo "World generation on first start can take several minutes."
