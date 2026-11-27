# pia-privoxy

A Docker image that routes [Privoxy](https://www.privoxy.org/) HTTP proxy and [microsocks](https://github.com/rofl0r/microsocks) SOCKS5 proxy traffic through a Private Internet Access (PIA) VPN tunnel.

- Alpine base
- OpenVPN + iptables kill switch (traffic is blocked if VPN drops)
- Privoxy on port 8118 (just forwarding, no content filtering)
- SOCKS5 on port 1080 (TCP `CONNECT` only, optional username/password auth)
- All PIA regions included

## Usage

### Docker

```bash
docker run -d \
  --cap-add NET_ADMIN \
  --device /dev/net/tun \
  -p 8118:8118 \
  -p 1080:1080 \
  -e PIA_USERNAME=your_username \
  -e PIA_PASSWORD=your_password \
  ghcr.io/wywywywy/pia-privoxy:latest
```

When running under WSL2, use `--privileged` instead of `--cap-add NET_ADMIN`.

Verify it works (the returned IP should be a PIA address):

```bash
curl --proxy http://localhost:8118 http://checkip.amazonaws.com/
curl --proxy socks5h://localhost:1080 http://checkip.amazonaws.com/
```

Use `socks5h://` (not `socks5://`) so hostnames are resolved inside the
container over the VPN rather than by the client's local DNS.

### Kubernetes

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: pia-creds
stringData:
  username: your_username
  password: your_password
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pia-privoxy
spec:
  replicas: 1
  selector:
    matchLabels:
      app: pia-privoxy
  template:
    metadata:
      labels:
        app: pia-privoxy
    spec:
      containers:
        - name: pia-privoxy
          image: ghcr.io/wywywywy/pia-privoxy:latest
          securityContext:
            capabilities:
              add: [NET_ADMIN]
          ports:
            - containerPort: 8118
            - containerPort: 1080
          env:
            - name: PIA_USERNAME
              valueFrom:
                secretKeyRef:
                  name: pia-creds
                  key: username
            - name: PIA_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: pia-creds
                  key: password
            - name: PIA_REGION
              value: netherlands
          livenessProbe:
            exec:
              command: [/healthcheck.sh]
            initialDelaySeconds: 90
            periodSeconds: 120
            timeoutSeconds: 10
            failureThreshold: 3
          readinessProbe:
            exec:
              command: [/healthcheck.sh]
            initialDelaySeconds: 90
            periodSeconds: 30
            timeoutSeconds: 10
            failureThreshold: 3
---
apiVersion: v1
kind: Service
metadata:
  name: pia-privoxy
spec:
  type: NodePort
  selector:
    app: pia-privoxy
  ports:
    - name: http
      port: 8118
      targetPort: 8118
      nodePort: 30118
    - name: socks
      port: 1080
      targetPort: 1080
      nodePort: 31080
```

## Environment variables

| Variable | Default | Description |
|---|---|---|
| `PIA_USERNAME` | — | PIA account username (required) |
| `PIA_PASSWORD` | — | PIA account password (required) |
| `PIA_REGION` | `netherlands` | VPN region (see below) |
| `PIA_DNS1` | `1.1.1.1` | Primary DNS server (set after VPN connects) |
| `PIA_DNS2` | `1.0.0.1` | Secondary DNS server |
| `SOCKS_PORT` | `1080` | SOCKS5 listen port |
| `SOCKS_USERNAME` | — | Optional SOCKS5 username (set together with `SOCKS_PASSWORD`) |
| `SOCKS_PASSWORD` | — | Optional SOCKS5 password |

Both proxies are open to anyone who can reach their ports unless SOCKS auth is
set, so restrict access with a firewall, NetworkPolicy, or by binding the
published ports to `127.0.0.1`.

The healthcheck interval can be overridden at runtime:

```bash
docker run --health-interval=60s ...
```

## Regions

Any filename from the `configs/` directory without the `.ovpn` extension. Examples:

```
netherlands  uk_london  us_east  us_silicon_valley
de_berlin    fr_paris   jp_tokyo  se_stockholm
```

## Publishing

Images are built for `linux/amd64` and `linux/arm64` and published to
`ghcr.io/wywywywy/pia-privoxy` on every version tag:

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## License

MIT — see [LICENSE](LICENSE).
