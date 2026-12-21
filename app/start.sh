#!/bin/sh
# Generates all secret-bearing configs from environment variables at boot.
# Nothing secret is baked into the image or repository.
set -eu
umask 077
export HOME=/tmp

CORE_BIN=${CORE_BIN:-/usr/local/bin/core}
EDGE_BIN=${EDGE_BIN:-/usr/local/bin/edge}
REFRESH_BIN=${REFRESH_BIN:-/usr/local/bin/refresh}
SEED_DIR=${SEED_DIR:-/etc/app/seeds}
APP_TMP=${APP_TMP:-/tmp/app}
PORT=${PORT:-10000}
PUBLIC_HOST=${PUBLIC_HOST:-${RENDER_EXTERNAL_HOSTNAME:-localhost}}
HEALTH_INTERVAL=${HEALTH_INTERVAL:-600}
REFRESH_SECONDS=${REFRESH_SECONDS:-21600}
FIRST_REFRESH_DELAY=${FIRST_REFRESH_DELAY:-20}
MAX_PER_COUNTRY=${MAX_PER_COUNTRY:-3}

fail() { echo "config error: $1" >&2; exit 1; }

[ -n "${UUID:-}" ] || fail "UUID env var is required"
[ -n "${FEED_TOKEN:-}" ] || fail "FEED_TOKEN env var is required"
[ -n "${JP_WS_PATH:-}" ] || fail "JP_WS_PATH env var is required"
[ -n "${US_WS_PATH:-}" ] || fail "US_WS_PATH env var is required"

echo "$UUID" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' \
  || fail "UUID format invalid"
echo "$FEED_TOKEN" | grep -Eq '^[A-Za-z0-9_-]{16,128}$' || fail "FEED_TOKEN format invalid"
echo "$JP_WS_PATH" | grep -Eq '^/[A-Za-z0-9_-]{8,128}$' || fail "JP_WS_PATH format invalid"
echo "$US_WS_PATH" | grep -Eq '^/[A-Za-z0-9_-]{8,128}$' || fail "US_WS_PATH format invalid"
[ "$JP_WS_PATH" != "$US_WS_PATH" ] || fail "JP_WS_PATH and US_WS_PATH must differ"
echo "$PUBLIC_HOST" | grep -Eq '^[A-Za-z0-9.-]+$' || fail "PUBLIC_HOST format invalid"
echo "$PORT" | grep -Eq '^[0-9]+$' || fail "PORT format invalid"

mkdir -p "$APP_TMP/feed" /tmp/lists
for f in "$SEED_DIR"/*.yaml; do
  b=$(basename "$f")
  [ -f "/tmp/lists/$b" ] || cp "$f" "/tmp/lists/$b"
done

# --- Mihomo (core) config ---
cat > "$APP_TMP/core.yaml" <<EOF
mode: rule
log-level: warning
ipv6: false
geodata-mode: false
geo-auto-update: false
external-controller: 127.0.0.1:19090
dns:
  enable: true
  ipv6: false
  nameserver: [1.1.1.1, 8.8.8.8]
listeners:
  - name: in-jp
    type: vless
    port: 18100
    listen: 127.0.0.1
    udp: true
    allow-insecure: true
    ws-path: "$JP_WS_PATH"
    users: [{username: u, uuid: "$UUID"}]
  - name: in-us
    type: vless
    port: 18101
    listen: 127.0.0.1
    udp: true
    allow-insecure: true
    ws-path: "$US_WS_PATH"
    users: [{username: u, uuid: "$UUID"}]
proxy-providers:
  jp:
    type: file
    path: /tmp/lists/jp.yaml
    health-check: {enable: true, url: http://www.gstatic.com/generate_204, interval: $HEALTH_INTERVAL, timeout: 8000, lazy: true}
  us:
    type: file
    path: /tmp/lists/us.yaml
    health-check: {enable: true, url: http://www.gstatic.com/generate_204, interval: $HEALTH_INTERVAL, timeout: 8000, lazy: true}
proxy-groups:
  - name: HOME-JP
    type: fallback
    use: [jp]
    url: "http://www.gstatic.com/generate_204"
    interval: $HEALTH_INTERVAL
    lazy: true
  - name: HOME-US
    type: fallback
    use: [us]
    url: "http://www.gstatic.com/generate_204"
    interval: $HEALTH_INTERVAL
    lazy: true
rules:
  - IN-NAME,in-jp,HOME-JP
  - IN-NAME,in-us,HOME-US
  - MATCH,REJECT
EOF

# --- Subscription feed (base64 of two vless:// links) ---
jp_enc=$(printf '%s' "$JP_WS_PATH" | sed 's#/#%2F#g')
us_enc=$(printf '%s' "$US_WS_PATH" | sed 's#/#%2F#g')
{
  printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&fp=chrome&type=ws&host=%s&path=%s#JP-Home\n' \
    "$UUID" "$PUBLIC_HOST" "$PUBLIC_HOST" "$PUBLIC_HOST" "$jp_enc"
  printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&fp=chrome&type=ws&host=%s&path=%s#US-Home\n' \
    "$UUID" "$PUBLIC_HOST" "$PUBLIC_HOST" "$PUBLIC_HOST" "$us_enc"
} | base64 | tr -d '\n' > "$APP_TMP/feed/list.txt"
printf '\n' >> "$APP_TMP/feed/list.txt"
chmod 600 "$APP_TMP/core.yaml" "$APP_TMP/feed/list.txt"

# --- Caddy (edge) config: TLS is terminated by Render, plain HTTP inside ---
cat > "$APP_TMP/edge.conf" <<EOF
{
	auto_https off
	admin off
}
:$PORT {
	handle /feed-$FEED_TOKEN {
		root * $APP_TMP/feed
		rewrite * /list.txt
		header Content-Type "text/plain; charset=utf-8"
		header Cache-Control "no-store"
		file_server
	}
	handle $JP_WS_PATH {
		reverse_proxy 127.0.0.1:18100
	}
	handle $US_WS_PATH {
		reverse_proxy 127.0.0.1:18101
	}
	handle {
		header Content-Type "text/html; charset=utf-8"
		respond "<!doctype html><html><head><meta charset=utf-8><title>Harbor</title></head><body><h1>Harbor</h1><p>Service is running.</p></body></html>" 200
	}
}
EOF
chmod 600 "$APP_TMP/edge.conf"

SAFE_PATHS=/tmp/lists GOMEMLIMIT=280MiB "$CORE_BIN" -d /tmp -f "$APP_TMP/core.yaml" &
core_pid=$!

refresh_pid=""
if [ "${DISABLE_REFRESH:-0}" != "1" ]; then
  REFRESH_SECONDS=$REFRESH_SECONDS FIRST_REFRESH_DELAY=$FIRST_REFRESH_DELAY \
  MAX_PER_COUNTRY=$MAX_PER_COUNTRY GOMEMLIMIT=48MiB "$REFRESH_BIN" &
  refresh_pid=$!
fi

GOMEMLIMIT=64MiB "$EDGE_BIN" run --config "$APP_TMP/edge.conf" --adapter caddyfile &
edge_pid=$!

trap 'kill $core_pid $edge_pid $refresh_pid 2>/dev/null; exit 0' TERM INT

# Supervisor: if any component dies, exit so the platform restarts us
# (otherwise the cover page could stay up while the node is dead).
while :; do
  kill -0 "$core_pid" 2>/dev/null || { echo "core exited" >&2; exit 1; }
  kill -0 "$edge_pid" 2>/dev/null || { echo "edge exited" >&2; exit 1; }
  if [ -n "$refresh_pid" ]; then
    kill -0 "$refresh_pid" 2>/dev/null || { echo "refresh exited" >&2; exit 1; }
  fi
  sleep 5
done
