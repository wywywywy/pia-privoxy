# ---------------------------------------------------------------------------
# Build microsocks (SOCKS5 server). It is only packaged in Alpine edge/testing,
# so compile the pinned upstream release instead.
# ---------------------------------------------------------------------------
FROM alpine:3.24 AS microsocks-build

ARG MICROSOCKS_VERSION=1.0.5

RUN apk add --no-cache build-base curl \
    && curl -fsSL "https://github.com/rofl0r/microsocks/archive/refs/tags/v${MICROSOCKS_VERSION}.tar.gz" \
        | tar -xz -C /tmp \
    && make -C "/tmp/microsocks-${MICROSOCKS_VERSION}" \
    && install -m 755 "/tmp/microsocks-${MICROSOCKS_VERSION}/microsocks" /usr/local/bin/microsocks

# ---------------------------------------------------------------------------
# Runtime image
# ---------------------------------------------------------------------------
FROM alpine:3.24

RUN apk add --no-cache \
    bash \
    openvpn \
    privoxy \
    iptables \
    curl \
    bind-tools \
    && mkdir -p /var/log/privoxy /etc/openvpn/pia /run

COPY --from=microsocks-build /usr/local/bin/microsocks /usr/local/bin/microsocks
COPY configs/ /etc/openvpn/pia/
COPY privoxy.conf /etc/privoxy/config
COPY entrypoint.sh   /entrypoint.sh
COPY openvpn-up.sh   /etc/openvpn/up.sh
COPY openvpn-down.sh /etc/openvpn/down.sh
COPY healthcheck.sh  /healthcheck.sh
RUN chmod +x /entrypoint.sh /healthcheck.sh /etc/openvpn/up.sh /etc/openvpn/down.sh

# PIA_REGION: filename (without .ovpn) from configs/
# PIA_USERNAME / PIA_PASSWORD: your PIA credentials
# SOCKS_USERNAME / SOCKS_PASSWORD: optional SOCKS5 auth (both or neither)
ENV PIA_REGION=netherlands \
    PIA_USERNAME="" \
    PIA_PASSWORD="" \
    PIA_DNS1=1.1.1.1 \
    PIA_DNS2=1.0.0.1 \
    SOCKS_PORT=1080 \
    SOCKS_USERNAME="" \
    SOCKS_PASSWORD=""

EXPOSE 8118 1080

# Checks Privoxy and microsocks are reachable AND traffic flows through the VPN.
# start-period gives OpenVPN time to connect before failures count.
# Interval can be overridden at runtime: docker run --health-interval=60s ...
# In k8s this is ignored; configure livenessProbe in the pod spec instead.
HEALTHCHECK --interval=120s --timeout=10s --start-period=90s --retries=3 \
    CMD ["/healthcheck.sh"]

ENTRYPOINT ["/entrypoint.sh"]
