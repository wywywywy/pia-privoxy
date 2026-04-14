#!/bin/bash
# Called by OpenVPN after the tunnel is established (requires --script-security 2).
# --route-noexec means OpenVPN won't touch routes itself; we own that here.

echo "up.sh: dev=${dev} vpn_gw=${route_vpn_gateway:-?} net_gw=${route_net_gateway:-?} trusted=${trusted_ip:-?}"

ORIG_GW=$(cat /tmp/original_gateway 2>/dev/null || echo "")
VPN_SERVER="${trusted_ip:-}"
VPN_GW="${route_vpn_gateway:-}"

# Add a bypass route for the VPN server through the original gateway so that
# VPN packets don't loop back through the tunnel once we redirect everything.
if [[ -n "$VPN_SERVER" && -n "$ORIG_GW" ]]; then
    ip route add "${VPN_SERVER}" via "${ORIG_GW}" 2>&1 && \
        echo "Bypass route: ${VPN_SERVER} via ${ORIG_GW}" || \
        echo "Bypass route already exists or failed — continuing"
fi

# Route all internet traffic through the VPN tunnel.
# Two /1 routes cover the full IPv4 space and take precedence over any /0 default.
if [[ -n "$VPN_GW" ]]; then
    ip route add 0.0.0.0/1   via "${VPN_GW}" dev tun0 2>&1 || true
    ip route add 128.0.0.0/1 via "${VPN_GW}" dev tun0 2>&1 || true
else
    ip route add 0.0.0.0/1   dev tun0 2>&1 || true
    ip route add 128.0.0.0/1 dev tun0 2>&1 || true
fi
echo "Routes after up.sh:"
ip route show

# DNS is set in entrypoint.sh after tun0 comes up, where env vars are in scope.
