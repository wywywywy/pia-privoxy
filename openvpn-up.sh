#!/bin/bash
# Called by OpenVPN after the tunnel is established.
# DNS servers are configured via PIA_DNS1 / PIA_DNS2 env vars.

cat > /etc/resolv.conf <<EOF
nameserver ${PIA_DNS1:-209.222.18.218}
nameserver ${PIA_DNS2:-209.222.18.222}
EOF

echo "DNS set to ${PIA_DNS1:-209.222.18.218} / ${PIA_DNS2:-209.222.18.222}"
