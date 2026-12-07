#!/bin/bash
set -euo pipefail

# ---------------------------------------------------------------------------
# Validate required environment variables
# ---------------------------------------------------------------------------
if [[ -z "${PIA_USERNAME:-}" || -z "${PIA_PASSWORD:-}" ]]; then
    echo "ERROR: PIA_USERNAME and PIA_PASSWORD must be set"
    exit 1
fi

if [[ -n "${SOCKS_USERNAME:-}" && -z "${SOCKS_PASSWORD:-}" ]] || \
   [[ -z "${SOCKS_USERNAME:-}" && -n "${SOCKS_PASSWORD:-}" ]]; then
    echo "ERROR: SOCKS_USERNAME and SOCKS_PASSWORD must be set together"
    exit 1
fi

VPN_CONFIG="/etc/openvpn/pia/${PIA_REGION}.ovpn"
if [[ ! -f "$VPN_CONFIG" ]]; then
    echo "ERROR: No config found for region '${PIA_REGION}'"
    echo "Available regions:"
    ls /etc/openvpn/pia/ | sed 's/\.ovpn$//' | sort
    exit 1
fi

# ---------------------------------------------------------------------------
# Parse connection details from the chosen .ovpn
# ---------------------------------------------------------------------------
VPN_HOST=$(grep "^remote " "$VPN_CONFIG" | awk '{print $2}' | head -1)
VPN_PORT=$(grep "^remote " "$VPN_CONFIG" | awk '{print $3}' | head -1)
VPN_PROTO=$(grep "^proto " "$VPN_CONFIG" | awk '{print $2}' | head -1 | tr -d '\r')

echo "Region  : ${PIA_REGION}"
echo "Endpoint: ${VPN_HOST}:${VPN_PORT}/${VPN_PROTO}"

# ---------------------------------------------------------------------------
# Clear state left by a previous run. In k8s a container restart keeps the
# pod's network namespace and its bind-mounted /etc/resolv.conf, so the old
# kill switch (OUTPUT DROP) and a resolver pointing at the tunnel or at
# 127.0.0.1 (down.sh) are still in place and would block the lookup below.
# ---------------------------------------------------------------------------
iptables -P INPUT   ACCEPT
iptables -P OUTPUT  ACCEPT
iptables -P FORWARD ACCEPT
iptables -F
iptables -X
printf 'nameserver %s\nnameserver %s\n' "${PIA_DNS1}" "${PIA_DNS2}" > /etc/resolv.conf

# ---------------------------------------------------------------------------
# Resolve VPN host → IPs now, before iptables locks things down
# (|| true: getent exits 2 on no match, which pipefail + set -e would turn
# into a silent exit before the error message below)
# ---------------------------------------------------------------------------
VPN_IPS=$(getent ahostsv4 "$VPN_HOST" 2>/dev/null | awk '{print $1}' | sort -u || true)
if [[ -z "$VPN_IPS" ]]; then
    echo "ERROR: Could not resolve ${VPN_HOST}"
    exit 1
fi
echo "Resolved: $(echo "$VPN_IPS" | tr '\n' ' ')"

# ---------------------------------------------------------------------------
# Capture original default gateway before iptables locks things down.
# up.sh reads this to add the VPN server bypass route.
# ---------------------------------------------------------------------------
ORIG_GW=$(ip route show default | awk '/default/ {print $3}' | head -1)
echo "$ORIG_GW" > /tmp/original_gateway
echo "Original gateway: ${ORIG_GW}"

# ---------------------------------------------------------------------------
# Ensure /dev/net/tun exists (required in k8s without a hostPath mount)
# ---------------------------------------------------------------------------
if [[ ! -c /dev/net/tun ]]; then
    mkdir -p /dev/net
    mknod /dev/net/tun c 10 200
    chmod 600 /dev/net/tun
    echo "Created /dev/net/tun"
fi

# ---------------------------------------------------------------------------
# Write credentials file (never appear on any command line)
# ---------------------------------------------------------------------------
printf '%s\n%s\n' "$PIA_USERNAME" "$PIA_PASSWORD" > /etc/openvpn/credentials.txt
chmod 600 /etc/openvpn/credentials.txt

# ---------------------------------------------------------------------------
# Build a working copy of the config, stripping options that break OpenVPN
# 2.5+ or that we pass explicitly on the command line
# ---------------------------------------------------------------------------
WORK_CONFIG="/tmp/pia.ovpn"
cp "$VPN_CONFIG" "$WORK_CONFIG"

# Remove bare "auth-user-pass" — we pass the file path as a flag instead
sed -i '/^auth-user-pass$/d'   "$WORK_CONFIG"
# Remove deprecated compression (VORACLE attack vector)
sed -i '/^compress/d'          "$WORK_CONFIG"
# Remove options removed in OpenVPN 2.5/2.6
sed -i '/^keysize/d'           "$WORK_CONFIG"
sed -i '/^ncp-disable/d'       "$WORK_CONFIG"
# Deprecated in OpenVPN 2.7 (keys are always persisted now)
sed -i '/^persist-key/d'       "$WORK_CONFIG"
# Replace hostname with the already-resolved IP so OpenVPN never needs DNS
# after the kill switch is active (kill switch blocks port 53)
FIRST_VPN_IP=$(echo "$VPN_IPS" | head -1)
sed -i "s|^remote ${VPN_HOST} |remote ${FIRST_VPN_IP} |" "$WORK_CONFIG"
echo "Pinned remote to ${FIRST_VPN_IP}"

# ---------------------------------------------------------------------------
# iptables kill switch
# All outbound traffic must go through tun0 (VPN tunnel).
# If OpenVPN drops, tun0 disappears and all forwarded traffic is blocked.
# ---------------------------------------------------------------------------
echo "Configuring iptables kill switch..."

iptables -F
iptables -X
iptables -P INPUT  DROP
iptables -P OUTPUT DROP
iptables -P FORWARD DROP

# Loopback — always allow
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

# Already-established connections — allow
iptables -A INPUT  -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# Allow OpenVPN to reach the VPN server (handshake + keepalives)
while IFS= read -r ip; do
    iptables -A OUTPUT -d "$ip" -p "$VPN_PROTO" --dport "$VPN_PORT" -j ACCEPT
done <<< "$VPN_IPS"

# Allow all traffic in/out through the VPN tunnel itself
iptables -A INPUT  -i tun0 -j ACCEPT
iptables -A OUTPUT -o tun0 -j ACCEPT

# Allow Privoxy access from any source on port 8118
# (access control is handled by k8s NetworkPolicy / NodePort)
iptables -A INPUT -p tcp --dport 8118 -j ACCEPT

# Allow SOCKS5 access from any source (same access-control model as Privoxy)
iptables -A INPUT -p tcp --dport "${SOCKS_PORT}" -j ACCEPT

echo "Kill switch active"

# ---------------------------------------------------------------------------
# Start OpenVPN in the background (no --daemon so logs go to stdout)
# ---------------------------------------------------------------------------
echo "Starting OpenVPN..."
openvpn \
    --config                   "$WORK_CONFIG" \
    --auth-user-pass           /etc/openvpn/credentials.txt \
    --auth-nocache \
    --data-ciphers             AES-128-CBC \
    --data-ciphers-fallback    AES-128-CBC \
    --route-noexec \
    --pull-filter ignore        "route-ipv6" \
    --pull-filter ignore        "ifconfig-ipv6" \
    --script-security          2 \
    --up                       /etc/openvpn/up.sh \
    --down                     /etc/openvpn/down.sh \
    &
OPENVPN_PID=$!

# ---------------------------------------------------------------------------
# Wait for tun0 to appear (VPN connected)
# ---------------------------------------------------------------------------
echo "Waiting for VPN tunnel (up to 90s)..."
CONNECTED=0
for i in $(seq 1 90); do
    if ip link show tun0 > /dev/null 2>&1; then
        VPN_IP=$(ip addr show tun0 | awk '/inet / {print $2}' | cut -d/ -f1)
        echo "VPN tunnel up — tun0 address: ${VPN_IP}"
        # Set DNS here in entrypoint where env vars are guaranteed to be in scope
        printf 'nameserver %s\nnameserver %s\n' "${PIA_DNS1}" "${PIA_DNS2}" > /etc/resolv.conf
        echo "DNS set to ${PIA_DNS1} / ${PIA_DNS2}"
        CONNECTED=1
        break
    fi
    sleep 1
done

if [[ "$CONNECTED" -eq 0 ]]; then
    echo "ERROR: VPN tunnel did not come up within 90 seconds"
    kill "$OPENVPN_PID" 2>/dev/null || true
    exit 1
fi

# ---------------------------------------------------------------------------
# Start Privoxy
# ---------------------------------------------------------------------------
echo "Starting Privoxy on 0.0.0.0:8118..."
privoxy --no-daemon /etc/privoxy/config &
PRIVOXY_PID=$!

# ---------------------------------------------------------------------------
# Start microsocks (SOCKS5). Credentials go via -u/-P; microsocks zeroes its
# argv after parsing so they don't linger in /proc/*/cmdline.
# ---------------------------------------------------------------------------
# -b 0.0.0.0 makes microsocks prefer IPv4 results when resolving targets;
# IPv6 isn't routed through the tunnel, so an AAAA-first answer would fail.
SOCKS_ARGS=(-i 0.0.0.0 -p "${SOCKS_PORT}" -b 0.0.0.0)
if [[ -n "${SOCKS_USERNAME:-}" ]]; then
    SOCKS_ARGS+=(-u "${SOCKS_USERNAME}" -P "${SOCKS_PASSWORD}")
    echo "Starting microsocks on 0.0.0.0:${SOCKS_PORT} (auth enabled)..."
else
    echo "Starting microsocks on 0.0.0.0:${SOCKS_PORT} (no auth)..."
fi
microsocks "${SOCKS_ARGS[@]}" &
SOCKS_PID=$!

# ---------------------------------------------------------------------------
# Signal handler — clean shutdown on SIGTERM / SIGINT
# ---------------------------------------------------------------------------
_shutdown() {
    echo "Shutting down..."
    kill "$PRIVOXY_PID"  2>/dev/null || true
    kill "$SOCKS_PID"    2>/dev/null || true
    kill "$OPENVPN_PID"  2>/dev/null || true
    wait  "$PRIVOXY_PID" 2>/dev/null || true
    wait  "$SOCKS_PID"   2>/dev/null || true
    wait  "$OPENVPN_PID" 2>/dev/null || true
    exit 0
}
trap _shutdown TERM INT

# ---------------------------------------------------------------------------
# Monitor both processes; exit (and let k8s restart the pod) if either dies
# ---------------------------------------------------------------------------
echo "Services running. Monitoring..."
while true; do
    sleep 10 &
    wait $!   # interruptible sleep so the trap fires promptly

    if ! kill -0 "$OPENVPN_PID" 2>/dev/null; then
        echo "ERROR: OpenVPN process exited unexpectedly"
        kill "$PRIVOXY_PID" "$SOCKS_PID" 2>/dev/null || true
        exit 1
    fi

    if ! kill -0 "$PRIVOXY_PID" 2>/dev/null; then
        echo "ERROR: Privoxy process exited unexpectedly"
        kill "$OPENVPN_PID" "$SOCKS_PID" 2>/dev/null || true
        exit 1
    fi

    if ! kill -0 "$SOCKS_PID" 2>/dev/null; then
        echo "ERROR: microsocks process exited unexpectedly"
        kill "$OPENVPN_PID" "$PRIVOXY_PID" 2>/dev/null || true
        exit 1
    fi
done
