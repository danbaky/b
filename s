    #!/bin/bash
    set -euo pipefail
    exec > >(tee -a /root/awg3-setup.log) 2>&1
    export DEBIAN_FRONTEND=noninteractive GOTOOLCHAIN=auto
    apt-get update -qq
    apt-get install -y -qq curl git build-essential ca-certificates golang-go >/dev/null
    SRC=/root/src; mkdir -p $SRC; cd $SRC
    [ -d amneziawg-go ] || git clone -q --depth 1 --branch v3.1.20260828 https://github.com/amnezia-vpn/amneziawg-go
    [ -d amneziawg-tools ] || git clone -q --depth 1 --branch v3.1.20260812 https://github.com/amnezia-vpn/amneziawg-tools
    cd $SRC/amneziawg-go && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /usr/local/bin/amneziawg-go .
    cd $SRC/amneziawg-tools/src && make clean >/dev/null 2>&1; make -j$(nproc) >/dev/null && install -m 755 wg /usr/local/bin/awg3
    install -d -m 700 /etc/amnezia
    [ -s /etc/amnezia/server.key ] || /usr/local/bin/awg3 genkey > /etc/amnezia/server.key
    chmod 600 /etc/amnezia/server.key; PRIV=$(cat /etc/amnezia/server.key)
    cat > /etc/amnezia/awg0.conf <<EOF
    [Interface]
    PrivateKey = $PRIV
    Address = 10.200.0.1/24
    ListenPort = 41641
    Jc = 7
    Jmin = 30
    Jmax = 1400
    S1 = 42
    S2 = 97
    S3 = 30
    S4 = 25
    H1 = 3748291562
    H2 = 1926483751
    H3 = 2857163948
    H4 = 694182537
    HeaderProtectionKey = R6N4p1c0iQhcOP1ZOKdpQRJAyGZNcUHk30XOEL2xy1k=

    [Peer]
    PublicKey = M+U4SGZ1xd/tZ2uhuUooxm4PusIQPj2anO6hBvgTRAk=
    AllowedIPs = 10.200.0.8/32

    [Peer]
    PublicKey = xQP18plsyGwv1l/tN6UWsFAFoW9Pao52rg9pseZTxg8=
    AllowedIPs = 10.200.0.9/32

    [Peer]
    PublicKey = SlRZwlPOCJZDS0u0grka1MDca6mRngA5XA5FySCwOWs=
    AllowedIPs = 10.200.0.4/32
    EOF
    chmod 600 /etc/amnezia/awg0.conf
    cat > /etc/systemd/system/awg3.service <<'UNIT'
    [Unit]
    Description=AmneziaWG 3.1 userspace (awg0)
    After=network-online.target
    Wants=network-online.target

    [Service]
    Type=simple
    Environment=WG_PROCESS_FOREGROUND=1
    ExecStartPre=-/sbin/ip link del awg0
    ExecStartPre=/sbin/ip tuntap add dev awg0 mode tun
    ExecStartPre=/sbin/ip link set awg0 up
    ExecStartPre=/sbin/ip addr add 10.200.0.1/24 dev awg0
    ExecStartPre=/usr/local/bin/awg3 setconf awg0 /etc/amnezia/awg0.conf
    ExecStart=/usr/local/bin/amneziawg-go awg0
    ExecStopPost=-/sbin/ip link del awg0
    Restart=always
    RestartSec=3

    [Install]
    WantedBy=multi-user.target
    UNIT
    echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-awg.conf; sysctl -q -p /etc/sysctl.d/99-awg.conf
    IF=$(ip route get 1.1.1.1 | awk '{print $5; exit}')
    iptables -t nat -C POSTROUTING -s 10.200.0.0/24 -o $IF -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.200.0.0/24 -o $IF -j MASQUERADE
    iptables -C FORWARD -i awg0 -o $IF -j ACCEPT 2>/dev/null || iptables -A FORWARD -i awg0 -o $IF -j ACCEPT
    iptables -C FORWARD -i $IF -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -i $IF -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    systemctl daemon-reload; systemctl enable awg3 >/dev/null 2>&1; systemctl restart awg3; sleep 3
    echo "SERVER_PUB=$(echo $PRIV | /usr/local/bin/awg3 pubkey)"
    echo "ENDPOINT=$(curl -fsS -m10 https://api.ipify.org)"
    /usr/local/bin/awg3 show awg0
