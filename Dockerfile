# syntax=docker/dockerfile:1
# Public-repo-safe image: no secrets baked in. All secret values are
# injected as environment variables at runtime (see app/start.sh).

FROM golang:1.23-alpine AS refresh-build
WORKDIR /src
COPY refresh/ ./
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o /out/refresh .

FROM --platform=linux/amd64 alpine:3.20
RUN apk add --no-cache ca-certificates \
 && cd /tmp \
 && wget -q https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/mihomo-linux-amd64-v1-v1.19.35.gz \
 && echo "9380a643f794c115f4ac25ee6a78267e88992290222dea2b3e3523ae5e622ccb  mihomo-linux-amd64-v1-v1.19.35.gz" | sha256sum -c - \
 && gzip -dc mihomo-linux-amd64-v1-v1.19.35.gz > /usr/local/bin/core \
 && wget -q https://github.com/caddyserver/caddy/releases/download/v2.11.9/caddy_2.11.9_linux_amd64.tar.gz \
 && echo "5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb  caddy_2.11.9_linux_amd64.tar.gz" | sha256sum -c - \
 && tar -xzf caddy_2.11.9_linux_amd64.tar.gz caddy \
 && mv caddy /usr/local/bin/edge \
 && rm -f mihomo-linux-amd64-v1-v1.19.35.gz caddy_2.11.9_linux_amd64.tar.gz
COPY app/ /etc/app/
COPY --from=refresh-build /out/refresh /usr/local/bin/refresh
RUN chmod +x /etc/app/start.sh /usr/local/bin/core /usr/local/bin/edge /usr/local/bin/refresh
EXPOSE 10000
CMD ["/bin/sh", "/etc/app/start.sh"]
