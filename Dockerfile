FROM alpine:3.21

RUN apk add --no-cache \
    bash \
    openvpn \
    privoxy \
    iptables \
    curl \
    bind-tools \
    && mkdir -p /var/log/privoxy /etc/openvpn/pia /run

COPY configs/ /etc/openvpn/pia/
COPY privoxy.conf /etc/privoxy/config
COPY entrypoint.sh   /entrypoint.sh
COPY openvpn-up.sh   /etc/openvpn/up.sh
COPY openvpn-down.sh /etc/openvpn/down.sh
RUN chmod +x /entrypoint.sh /etc/openvpn/up.sh /etc/openvpn/down.sh

# PIA_REGION: filename (without .ovpn) from configs/
# PIA_USERNAME / PIA_PASSWORD: your PIA credentials
ENV PIA_REGION=netherlands \
    PIA_USERNAME="" \
    PIA_PASSWORD="" \
    PIA_DNS1=209.222.18.218 \
    PIA_DNS2=209.222.18.222

EXPOSE 8118

# Checks Privoxy is reachable AND traffic flows through the VPN.
# start-period gives OpenVPN time to connect before failures count.
# Interval can be overridden at runtime: docker run --health-interval=60s ...
# In k8s this is ignored; configure livenessProbe in the pod spec instead.
HEALTHCHECK --interval=120s --timeout=10s --start-period=90s --retries=3 \
    CMD curl -sf --max-time 8 --proxy http://localhost:8118 http://checkip.amazonaws.com/ -o /dev/null || exit 1

ENTRYPOINT ["/entrypoint.sh"]
