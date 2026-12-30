export PATH=/usr/sbin:/usr/bin:/sbin:/bin
set -euo pipefail
install -o root -g root -m 0755 /home/ytang/auth-migration/minecraft-gateway-msg /usr/local/sbin/minecraft-gateway-msg
t=$(mktemp)
echo 'ytang ALL=(root) NOPASSWD: /usr/local/sbin/minecraft-gateway-msg' > "$t"
visudo -cf "$t"
install -o root -g root -m 0440 "$t" /etc/sudoers.d/minecraft-gateway-msg
rm -f "$t"
visudo -c >/dev/null && echo sudoers-ok
/usr/local/sbin/minecraft-gateway-msg list | grep reminder_subtitle
