# Terraria (sidecar on the Minecraft host)

Official PC vanilla dedicated server in its **own** Docker Compose project.
It must not be added to `/opt/minecraft/compose.yaml` and must not be started
with that project's `docker compose up`.

- Image: `ryshe/terraria:vanilla-1.4.5.8` (vanilla only; `:latest` is TShock)
- World: new medium map, classic difficulty, name `World`, no password
- Listen: `7777/tcp` and `7777/udp`
- Data: `/opt/terraria/data` (worlds, `serverconfig.txt`, logs)
- Limits: `768m` RAM, `1024m` RAM+swap, `0.5` CPU
- Network: bridge `172.30.1.0/24` (Minecraft uses `172.30.0.0/24`)

## Memory warning

The host has about 3.6 GiB RAM. The Paper container is limited to 3200m and
has peaked near that. Available RAM is often around 1.3 GiB, but if Paper's
heap grows toward `-Xmx2560M`, a Terraria process will push the host into
swap and can stall Minecraft. Review `free -h` and Paper's live RSS before
starting, and do not raise this compose's memory limits.

## Deploy (root / sudo on the host)

Files are in this directory. On the host:

```bash
sudo ./install.sh
```

`install.sh` copies compose + unit to `/opt/terraria`, creates the data
dirs, allows `7777/tcp` and `7777/udp` in host `ufw` if present, pulls the
image, and starts only this compose project.

Manual equivalent:

```bash
sudo install -d -m 0755 /opt/terraria /opt/terraria/data/{worlds,config,logs}
sudo cp compose.yaml /opt/terraria/compose.yaml
sudo cp serverconfig.txt /opt/terraria/data/config/serverconfig.txt
sudo cp terraria.service /etc/systemd/system/terraria.service
sudo ufw allow 7777/tcp comment 'Terraria'
sudo ufw allow 7777/udp comment 'Terraria'
sudo docker compose -f /opt/terraria/compose.yaml --project-directory /opt/terraria pull
sudo docker compose -f /opt/terraria/compose.yaml --project-directory /opt/terraria up -d
sudo systemctl daemon-reload
sudo systemctl enable terraria.service
sudo docker compose -f /opt/terraria/compose.yaml --project-directory /opt/terraria logs -f
```

First start auto-creates `world.wld` (several minutes). After that the same
`up -d` just loads the existing world.

## Public access

Opening the host firewall is not enough. This machine is a Tencent Lighthouse
instance (`lhins-2kgym6y2`, public IP `118.89.112.131`, region `ap-shanghai`).
In the Lighthouse console, add firewall rules for **7777 TCP** and **7777 UDP**
(source `0.0.0.0/0`). There is no `tccli` or API credential on the host to do
this from the shell.

Players connect with Terraria **1.4.5.8** (PC) to `118.89.112.131:7777`, no
password.

## Do not

- Stop, restart, rebuild, or change limits on the `minecraft` container
- Run any `docker compose` command inside `/opt/minecraft`
- Commit worlds, logs, or a server password
