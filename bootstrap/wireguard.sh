#!/usr/bin/env bash
# Admin VPN for one stage's VM: WireGuard on the VM itself (ADR-0013, docs/runbooks/admin-vpn.md).
#
#   sudo STAGE=test ./bootstrap/wireguard.sh                          # set up the server (idempotent)
#   sudo STAGE=test ./bootstrap/wireguard.sh add-peer <name> <pubkey> # add or replace a client, print its config
#   sudo STAGE=test ./bootstrap/wireguard.sh remove-peer <name>
#   sudo STAGE=test ./bootstrap/wireguard.sh list
#
# Clients generate their own key pair (the WireGuard app does this); only the public key reaches the VM. A connected
# client routes the VM (API server on :6443) and the k3s pod and service networks through the tunnel, so it reaches
# Argo CD, CoreDNS and, through its NetworkPolicy, PostgreSQL without SSH tunnels or port-forwards.
set -euo pipefail

STAGE="${STAGE:-}"
WG_DIR=/etc/wireguard
WG_IF=wg0
WG_PORT=51820
# k3s defaults (bootstrap/install.sh does not change them); both stages use the same ranges.
K3S_POD_CIDR=10.42.0.0/16
K3S_SERVICE_CIDR=10.43.0.0/16
K3S_DNS=10.43.0.10

log() { printf '\n==> %s\n' "$*"; }
die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[[ "$(id -u)" -eq 0 ]] || die "run as root (sudo)"
case "$STAGE" in
  # The VPN range must match the PostgreSQL NetworkPolicy patch of the overlay (environments/<stage>/postgres).
  test)
    VPN_PREFIX=10.200.0
    ENDPOINT_HOST="${WG_ENDPOINT:-test.myatlas.dev}"
    ;;
  prod)
    VPN_PREFIX=10.201.0
    ENDPOINT_HOST="${WG_ENDPOINT:-myatlas.dev}"
    ;;
  *) die "set STAGE=test or STAGE=prod" ;;
esac
PEERS_DIR="$WG_DIR/peers"
NODE_IP="$(ip -4 -o addr show dev eth0 | awk '{split($4, a, "/"); print a[1]; exit}')"
[[ -n "$NODE_IP" ]] || die "no IPv4 address on eth0"

# Writes wg0.conf from the server key and the peer files, then applies it without dropping existing sessions.
render() {
  {
    printf '# Written by atlas-infra bootstrap/wireguard.sh; change peers with the script, not here.\n'
    printf '[Interface]\nAddress = %s.1/24\nListenPort = %s\nPrivateKey = %s\n' \
      "$VPN_PREFIX" "$WG_PORT" "$(cat "$WG_DIR/server.key")"
    local peer
    for peer in "$PEERS_DIR"/*.conf; do
      [[ -e "$peer" ]] || continue
      printf '\n'
      cat "$peer"
    done
  } >"$WG_DIR/$WG_IF.conf.new"
  chmod 600 "$WG_DIR/$WG_IF.conf.new"
  mv "$WG_DIR/$WG_IF.conf.new" "$WG_DIR/$WG_IF.conf"
  if ip link show "$WG_IF" >/dev/null 2>&1; then
    wg syncconf "$WG_IF" <(wg-quick strip "$WG_IF")
  else
    systemctl enable --now "wg-quick@$WG_IF"
  fi
}

setup() {
  log "WireGuard server $WG_IF ($VPN_PREFIX.1/24, UDP $WG_PORT)"
  if ! command -v wg >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq wireguard-tools >/dev/null
  fi
  install -d -m 700 "$WG_DIR" "$PEERS_DIR"
  if [[ ! -s "$WG_DIR/server.key" ]]; then
    (umask 077 && wg genkey >"$WG_DIR/server.key")
  fi
  wg pubkey <"$WG_DIR/server.key" >"$WG_DIR/server.pub"
  # k3s already enables forwarding; keep it explicit for the tunnel.
  printf 'net.ipv4.ip_forward = 1\n' >/etc/sysctl.d/90-atlas-wireguard.conf
  sysctl -q -p /etc/sysctl.d/90-atlas-wireguard.conf
  render
  wg show "$WG_IF" | head -4
}

add_peer() {
  local name="$1" pubkey="$2" file addr n
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || die "peer name: lowercase letters, digits and dashes"
  [[ "$pubkey" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "not a WireGuard public key: $pubkey"
  [[ -s "$WG_DIR/server.pub" ]] || setup
  file="$PEERS_DIR/$name.conf"
  addr="$(awk -F' = ' '/^AllowedIPs/ {print $2}' "$file" 2>/dev/null || true)"
  if [[ -z "$addr" ]]; then
    for n in $(seq 2 254); do
      grep -qx "AllowedIPs = $VPN_PREFIX.$n/32" "$PEERS_DIR"/*.conf 2>/dev/null || {
        addr="$VPN_PREFIX.$n/32"
        break
      }
    done
    [[ -n "$addr" ]] || die "no free address in $VPN_PREFIX.0/24"
  fi
  printf '# %s\n[Peer]\nPublicKey = %s\nAllowedIPs = %s\n' "$name" "$pubkey" "$addr" >"$file"
  chmod 600 "$file"
  render
  log "Client config for '$name': keep the PrivateKey line the WireGuard app generated, replace the rest with"
  cat <<EOF
[Interface]
Address = ${addr}

[Peer]
PublicKey = $(cat "$WG_DIR/server.pub")
Endpoint = ${ENDPOINT_HOST}:${WG_PORT}
AllowedIPs = ${VPN_PREFIX}.1/32, ${NODE_IP}/32, ${K3S_POD_CIDR}, ${K3S_SERVICE_CIDR}
PersistentKeepalive = 25
EOF
  printf '\nCluster DNS: %s (see the runbook for /etc/resolver/cluster.local).\n' "$K3S_DNS"
}

remove_peer() {
  local name="$1"
  [[ -f "$PEERS_DIR/$name.conf" ]] || die "no peer '$name'"
  rm -f "$PEERS_DIR/$name.conf"
  render
  log "removed '$name'"
}

case "${1:-setup}" in
  setup) setup ;;
  add-peer)
    [[ $# -eq 3 ]] || die "usage: $0 add-peer <name> <public-key>"
    add_peer "$2" "$3"
    ;;
  remove-peer)
    [[ $# -eq 2 ]] || die "usage: $0 remove-peer <name>"
    remove_peer "$2"
    ;;
  list) wg show "$WG_IF" ;;
  *) die "unknown command: $1 (setup, add-peer, remove-peer, list)" ;;
esac
