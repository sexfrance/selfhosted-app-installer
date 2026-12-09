# shellcheck shell=bash
# WireGuard VPN, with a first device ready to import (config file and QR
# code). Runs on the host itself (kernel module), not in Docker.
#
# The keys are made on this server. An existing /etc/wireguard/wg0.conf that
# velo-apps did not write is left alone.

WG_CONF=/etc/wireguard/wg0.conf
WG_MARK="# Written by velo-apps."

install_wireguard() {
  if in_container; then
    fail "WireGuard needs a virtual machine or a dedicated server: it does not run inside a container (it needs its kernel module)."
  fi
  if [ -s "$WG_CONF" ] && ! grep -qF "$WG_MARK" "$WG_CONF"; then
    fail "This server already has a WireGuard setup ($WG_CONF) made outside velo-apps, so velo-apps leaves it as it is."
  fi
  step 15 "Installing WireGuard"
  if [ "$OS_FAMILY" = debian ]; then
    pkg_install wireguard-tools iptables qrencode
  else
    pkg_install wireguard-tools ||
      fail "WireGuard's tools (wireguard-tools) could not be installed from this system's package sources. On RHEL 8 and its rebuilds, enable EPEL first (dnf install epel-release), then run the same command again."
    pkg_install iptables-nft || pkg_install iptables || true
    pkg_install qrencode || true
  fi
  modprobe wireguard 2>/dev/null || true
  local port iface spriv spub cpriv cpub psk zone
  iface="$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"
  if [ -z "$iface" ]; then iface="$(ip -6 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"; fi
  [ -n "$iface" ] || fail "This server has no default route, so the VPN would have nowhere to send traffic."
  step 40 "Creating the VPN keys"
  mkdir -p /etc/wireguard
  chmod 700 /etc/wireguard
  if [ -s "$WG_CONF" ]; then
    port="$(awk -F' *= *' '/^ListenPort/ {print $2; exit}' "$WG_CONF")"
    if [ -n "$APP_PORT" ] && [ "$APP_PORT" != "$port" ]; then
      say "    The VPN already listens on port $port and your devices use it, so it stays there."
    fi
    APP_PORT="$port"
    save_options
  else
    choose_port 51820 udp 51821 51822 51823 51824
    port="$APP_PORT"
    need_port "$port" udp ""
    spriv="$(wg genkey)"
    spub="$(printf '%s' "$spriv" | wg pubkey)"
    cpriv="$(wg genkey)"
    cpub="$(printf '%s' "$cpriv" | wg pubkey)"
    psk="$(wg genpsk)"
    umask 077
    cat > "$WG_CONF" <<EOF
$WG_MARK Add devices with more [Peer] blocks (AllowedIPs 10.8.0.3/32, ...).
[Interface]
Address = 10.8.0.1/24, fd42:8:0::1/64
ListenPort = $port
PrivateKey = $spriv
PostUp = iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o $iface -j MASQUERADE; iptables -A FORWARD -i wg0 -j ACCEPT; iptables -A FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; ip6tables -t nat -A POSTROUTING -s fd42:8:0::/64 -o $iface -j MASQUERADE || true
PostDown = iptables -t nat -D POSTROUTING -s 10.8.0.0/24 -o $iface -j MASQUERADE; iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; ip6tables -t nat -D POSTROUTING -s fd42:8:0::/64 -o $iface -j MASQUERADE || true

# First device
[Peer]
PublicKey = $cpub
PresharedKey = $psk
AllowedIPs = 10.8.0.2/32, fd42:8:0::2/128
EOF
    cat > "$VELO_INFO/wireguard-client.conf" <<EOF
[Interface]
PrivateKey = $cpriv
Address = 10.8.0.2/32, fd42:8:0::2/128
DNS = 1.1.1.1, 9.9.9.9

[Peer]
PublicKey = $spub
PresharedKey = $psk
Endpoint = $(url_host):$port
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
    umask 022
    chmod 600 "$WG_CONF" "$VELO_INFO/wireguard-client.conf"
  fi
  step 70 "Starting the VPN"
  cat > /etc/sysctl.d/99-velo-apps-wireguard.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
net.ipv6.conf.$iface.accept_ra = 2
EOF
  sysctl --system >/dev/null 2>&1 || true
  # firewalld forwards nothing between interfaces by default: let the VPN's
  # traffic in (wg0 in the trusted zone) and out (masquerade on the zone of
  # the internet side). Uninstall takes back what was added here.
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    zone="$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null || firewall-cmd --get-default-zone)"
    if ! firewall-cmd --quiet --zone="$zone" --query-masquerade && firewall-cmd --quiet --permanent --zone="$zone" --add-masquerade; then
      echo "$zone" > "$STATE_DIR/firewalld-masquerade"
    fi
    firewall-cmd --quiet --permanent --zone=trusted --add-interface=wg0 >/dev/null 2>&1 || true
    firewall-cmd --quiet --reload || true
  fi
  systemctl enable wg-quick@wg0 >/dev/null 2>&1 || true
  systemctl restart wg-quick@wg0
  open_port "$port" udp
  if command -v qrencode >/dev/null 2>&1; then
    qrencode -t ansiutf8 < "$VELO_INFO/wireguard-client.conf" > "$VELO_INFO/wireguard-client.qr.txt" || true
    qrencode -o "$VELO_INFO/wireguard-client.png" < "$VELO_INFO/wireguard-client.conf" || true
  fi
  write_info <<EOF
Server:    $(url_host):$port (UDP)
Device 1:  $VELO_INFO/wireguard-client.conf
QR code:   cat $VELO_INFO/wireguard-client.qr.txt   (scan it with the WireGuard phone app)

Your first device's config:

$(cat "$VELO_INFO/wireguard-client.conf")
EOF
}

# $1 = 1: also delete the keys and the device configs.
uninstall_wireguard() {
  local zone
  systemctl disable --now wg-quick@wg0 >/dev/null 2>&1 || true
  rm -f /etc/sysctl.d/99-velo-apps-wireguard.conf
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --quiet --permanent --zone=trusted --remove-interface=wg0 >/dev/null 2>&1 || true
    if [ -s "$STATE_DIR/firewalld-masquerade" ]; then
      zone="$(cat "$STATE_DIR/firewalld-masquerade")"
      firewall-cmd --quiet --permanent --zone="$zone" --remove-masquerade >/dev/null 2>&1 || true
      rm -f "$STATE_DIR/firewalld-masquerade"
    fi
    firewall-cmd --quiet --reload >/dev/null 2>&1 || true
  fi
  if [ "$1" = 1 ]; then
    if [ -f "$WG_CONF" ] && grep -qF "$WG_MARK" "$WG_CONF"; then rm -f "$WG_CONF"; fi
    rm -f "$VELO_INFO"/wireguard-client.conf "$VELO_INFO"/wireguard-client.qr.txt "$VELO_INFO"/wireguard-client.png
  fi
}
