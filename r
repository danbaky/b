#!/bin/sh
# userspace AWG 3.1 на OpenWrt: tun + демон + setconf + правило/маршрут pbr + вотчдог
set -u
IFACE=${WG_IFACE:-awg}
ADDR=${WG_ADDR:-10.200.0.4/32}
GW=${WG_GW:-10.200.0.4}
CONF=${WG_CONF:-/etc/amnezia/awg0.conf}
WGB=$(command -v awg3 || command -v awg)
TABLE=pbr_awg
MARK=0x20000

log() { logger -t awg3 "$*"; }

ip link del "$IFACE" 2>/dev/null || true
ip tuntap add dev "$IFACE" mode tun
ip link set "$IFACE" up
ip addr add "$ADDR" dev "$IFACE" 2>/dev/null || true

WG_PROCESS_FOREGROUND=1 /usr/local/bin/amneziawg-go "$IFACE" &
P=$!
trap 'kill $P 2>/dev/null || true' EXIT INT TERM

grep -viE '^(Address|DNS|MTU|Table|PreUp|PostUp|PreDown|PostDown|SaveConfig)[[:space:]]*=|^[[:space:]]*#|^[[:space:]]*$' "$CONF" > /tmp/awg0.setconf

i=0
OK=0
while [ $i -lt 120 ]; do
  if $WGB setconf "$IFACE" /tmp/awg0.setconf 2>/tmp/awg0.err; then OK=1; break; fi
  i=$((i+1)); sleep 1
done
if [ $OK -eq 1 ]; then log "setconf applied"; else log "setconf FAILED: $(head -1 /tmp/awg0.err 2>/dev/null)"; fi

# правило pbr: помеченный трафик в таблицу pbr_awg
ip rule show | grep -q "lookup $TABLE" || ip rule add fwmark $MARK/0xff0000 lookup $TABLE pref 29998
# маршрут в таблицу pbr
ip route replace default via "$GW" dev "$IFACE" table $TABLE

# forward/NAT в fw4 (nft), идемпотентно
nft list chain inet fw4 forward 2>/dev/null | grep -q "oifname \"$IFACE\"" || {
  nft insert rule inet fw4 forward iifname "br-lan" oifname "$IFACE" accept
  nft insert rule inet fw4 forward iifname "$IFACE" oifname "br-lan" ct state established,related accept
}
nft list chain inet fw4 srcnat 2>/dev/null | grep -q "oifname \"$IFACE\" masquerade" \
  || nft insert rule inet fw4 srcnat ip saddr 192.168.50.0/24 oifname "$IFACE" masquerade

# вотчдог: pbr при рестарте может затирать правило и маршрут
(
  while sleep 30; do
    ip link show "$IFACE" >/dev/null 2>&1 || exit 0
    ip rule show | grep -q "lookup $TABLE" || ip rule add fwmark $MARK/0xff0000 lookup $TABLE pref 29998
    ip route show table $TABLE 2>/dev/null | grep -q "^default" || ip route replace default via "$GW" dev "$IFACE" table $TABLE
  done
) &
WD=$!
trap 'kill $P $WD 2>/dev/null || true' EXIT INT TERM

wait $P
