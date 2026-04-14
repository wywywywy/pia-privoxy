#!/bin/bash
# Called by OpenVPN when the tunnel goes down.
# Restore a safe (non-resolving) state so DNS queries fail closed
# rather than leaking to the host resolver.
echo "nameserver 127.0.0.1" > /etc/resolv.conf
echo "VPN tunnel down — DNS resolver cleared"
