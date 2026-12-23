#!/bin/bash
# Healthy only if BOTH proxies are reachable and traffic flows through the VPN.
# Used by the Docker HEALTHCHECK and suitable for k8s exec probes.
# Failures print the reason, which k8s shows in the probe event.
set -uo pipefail

# Tried in order; a proxy passes if either target answers, so an outage at one
# site doesn't restart a working VPN. Worst case is 2 proxies x 2 targets x 2s,
# which stays inside the 10s probe timeout.
URLS=("http://checkip.amazonaws.com/" "http://cp.cloudflare.com/")

SOCKS_AUTH=""
if [[ -n "${SOCKS_USERNAME:-}" ]]; then
    SOCKS_AUTH="${SOCKS_USERNAME}:${SOCKS_PASSWORD}@"
fi

check() {
    local name="$1" proxy="$2" url err
    for url in "${URLS[@]}"; do
        if err=$(curl -sSf --max-time 2 --proxy "$proxy" "$url" -o /dev/null 2>&1); then
            return 0
        fi
        echo "${name} -> ${url}: ${err}"
    done
    return 1
}

check privoxy "http://localhost:8118" || exit 1
check socks   "socks5h://${SOCKS_AUTH}localhost:${SOCKS_PORT:-1080}" || exit 1
