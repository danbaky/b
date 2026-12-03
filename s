#!/bin/bash
# AmneziaWG 3.1 server bootstrap (userspace amneziawg-go), idempotent.
# Log: /root/awg3-setup.log
set -eo pipefail
exec > >(tee -a /root/awg3-setup.log) 2>&1
export DEBIAN_FRONTEND=noninteractive GOTOOLCHAIN=auto

echo "[*] start $(date -u +%FT%TZ)"

if ! command -v awg3 >/dev/null 2>&1 || [ ! -x /usr/local/bin/amneziawg-go ]; then
  apt-get update -qq
  apt-get install -y -qq curl git build-essential ca-certificates golang-go iptables
  SRC=/root/src; mkdir -p "$SRC"
  [ -d "$SRC/amneziawg-go" ] || git clone -q --depth 1 --branch v3.1.20260828 https://github.com/amnezia-vpn/amneziawg-go "$SRC/amneziawg-go"
  [ -d "$SRC/amneziawg-tools" ] || git clone -q --depth 1 --branch v3.1.20260812 https://github.com/amnezia-vpn/amneziawg-tools "$SRC/amneziawg-tools"
  cd "$SRC/amneziawg-go" && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /usr/local/bin/amneziawg-go . || echo "[!] go build failed"
  cd "$SRC/amneziawg-tools/src" && make -j"$(nproc)" >/dev/null 2>&1 && install -m 755 wg /usr/local/bin/awg3 || echo "[!] tools build failed"
fi

umask 077
install -d -m 700 /etc/amnezia
[ -s /etc/amnezia/server.key ] || /usr/local/bin/awg3 genkey > /etc/amnezia/server.key
[ -s /etc/amnezia/hpk.key ]    || /usr/local/bin/awg3 genkey > /etc/amnezia/hpk.key
chmod 600 /etc/amnezia/server.key /etc/amnezia/hpk.key
PRIV=$(cat /etc/amnezia/server.key)
HPK=$(cat /etc/amnezia/hpk.key)

printf '%s\n' \
"[Interface]" \
"PrivateKey = $PRIV" \
"Address = 10.200.0.1/24" \
"ListenPort = 41641" \
"Jc = 7" "Jmin = 30" "Jmax = 1400" \
"S1 = 42" "S2 = 97" "S3 = 30" "S4 = 25" \
"H1 = 3748291562" "H2 = 1926483751" "H3 = 2857163948" "H4 = 694182537" \
"HeaderProtectionKey = $HPK" "" \
"[Peer]" "# opi-hermes .198" \
"PublicKey = M+U4SGZ1xd/tZ2uhuUooxm4PusIQPj2anO6hBvgTRAk=" \
"AllowedIPs = 10.200.0.8/32" "" \
"[Peer]" "# orangepi4pro .199" \
"PublicKey = xQP18plsyGwv1l/tN6UWsFAFoW9Pao52rg9pseZTxg8=" \
"AllowedIPs = 10.200.0.9/32" "" \
"[Peer]" "# router 2.108" \
"PublicKey = SlRZwlPOCJZDS0u0grka1MDca6mRngA5XA5FySCwOWs=" \
"AllowedIPs = 10.200.0.4/32" > /etc/amnezia/awg0.conf
chmod 600 /etc/amnezia/awg0.conf

printf '%s\n' \
"#!/bin/bash" \
"for i in \$(seq 1 40); do" \
"  if /usr/local/bin/awg3 setconf awg0 /etc/amnezia/awg0.conf 2>/dev/null; then" \
"    echo '[*] setconf applied'; exit 0" \
"  fi" \
"  sleep 1" \
"done" \
"echo '[!] setconf failed after 40 tries'; exit 1" > /usr/local/bin/awg3-apply
chmod 755 /usr/local/bin/awg3-apply

printf '%s\n' \
"[Unit]" \
"Description=AmneziaWG 3.1 userspace awg0" \
"After=network-online.target" \
"Wants=network-online.target" "" \
"[Service]" \
"Type=simple" \
"Environment=WG_PROCESS_FOREGROUND=1" \
"ExecStartPre=-/sbin/ip link del awg0" \
"ExecStartPre=/sbin/ip tuntap add dev awg0 mode tun" \
"ExecStartPre=/sbin/ip link set awg0 up" \
"ExecStartPre=/sbin/ip addr add 10.200.0.1/24 dev awg0" \
"ExecStart=/usr/local/bin/amneziawg-go awg0" \
"ExecStartPost=/usr/local/bin/awg3-apply" \
"ExecStopPost=-/sbin/ip link del awg0" \
"Restart=always" "RestartSec=3" "" \
"[Install]" \
"WantedBy=multi-user.target" > /etc/systemd/system/awg3.service

echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-awg.conf
sysctl -q -p /etc/sysctl.d/99-awg.conf || true
IF=$(ip route get 1.1.1.1 | awk '{print $5; exit}')
command -v iptables >/dev/null 2>&1 || apt-get install -y -qq iptables || true
if command -v iptables >/dev/null 2>&1; then
  iptables -t nat -C POSTROUTING -s 10.200.0.0/24 -o "$IF" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.200.0.0/24 -o "$IF" -j MASQUERADE || echo "[!] nat rule failed"
  iptables -C FORWARD -i awg0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -i awg0 -j ACCEPT || echo "[!] fwd rule failed"
  iptables -C FORWARD -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || echo "[!] fwd est rule failed"
else
  echo "[!] iptables недоступен, NAT не настроен"
fi

systemctl daemon-reload
systemctl enable awg3 >/dev/null 2>&1 || true
systemctl restart awg3
sleep 3

echo
echo "=========== RESULT ==========="
echo "SERVER_PUB=$(echo "$PRIV" | /usr/local/bin/awg3 pubkey)"
echo "HPK=$HPK"
echo "ENDPOINT=$(curl -fsS -m10 https://api.ipify.org || echo '?')"
echo "IFACE=$IF"
/usr/local/bin/awg3 show awg0 2>&1 | head -12
echo "service: $(systemctl is-active awg3)"
echo "=============================="
