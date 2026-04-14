#!/bin/bash
# Called by OpenVPN after the tunnel is established (requires --script-security 2).
# --route-noexec means OpenVPN won't touch routes itself; we own that here.

# Add a bypass route for the VPN server through the original gateway so that
# VPN packets don't try to loop back through the tunnel.
if [[ -n "${trusted_ip:-}" && -n "${route_net_gateway:-}" ]]; then
    ip route add "${trusted_ip}" via "${route_net_gateway}" 2>/dev/null || true
    echo "Bypass route: ${trusted_ip} via ${route_net_gateway}"
fi

# Route all internet traffic through the VPN tunnel.
# Two /1 routes cover the full IPv4 space and take precedence over any /0 default.
ip route add 0.0.0.0/1   dev tun0 2>/dev/null || true
ip route add 128.0.0.0/1 dev tun0 2>/dev/null || true
echo "Default routes added via tun0"

# Set DNS
cat > /etc/resolv.conf <<EOF
nameserver ${PIA_DNS1:-209.222.18.218}
nameserver ${PIA_DNS2:-209.222.18.222}
EOF
echo "DNS set to ${PIA_DNS1:-209.222.18.218} / ${PIA_DNS2:-209.222.18.222}"
