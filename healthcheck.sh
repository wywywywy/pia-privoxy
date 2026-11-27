#!/bin/bash
# Healthy only if BOTH proxies are reachable and traffic flows through the VPN.
# Used by the Docker HEALTHCHECK and suitable for k8s exec probes.
set -euo pipefail

URL="http://checkip.amazonaws.com/"

curl -sf --max-time 4 --proxy "http://localhost:8118" "$URL" -o /dev/null

SOCKS_AUTH=""
if [[ -n "${SOCKS_USERNAME:-}" ]]; then
    SOCKS_AUTH="${SOCKS_USERNAME}:${SOCKS_PASSWORD}@"
fi
curl -sf --max-time 4 --proxy "socks5h://${SOCKS_AUTH}localhost:${SOCKS_PORT:-1080}" "$URL" -o /dev/null
