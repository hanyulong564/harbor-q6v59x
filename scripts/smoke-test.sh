#!/bin/sh
# Local smoke test with dummy secrets. No volunteer-exit connections:
# refresher disabled, health checks lazy, we only hit cover page + feed.
set -eu
cd "$(dirname "$0")/.."
export UUID=11111111-2222-3333-4444-555555555555
export FEED_TOKEN=dummytokendummytokendummytoken12
export JP_WS_PATH=/dummyjppath12345
export US_WS_PATH=/dummyuspath12345
export PUBLIC_HOST=harbor-q6v59x.onrender.com
export PORT=18080
export DISABLE_REFRESH=1
export CORE_BIN=${CORE_BIN:-$HOME/workspace/unikraft-tunnel/rootfs/usr/local/bin/core}
export EDGE_BIN=${EDGE_BIN:-$HOME/workspace/unikraft-tunnel/rootfs/usr/local/bin/edge}
export SEED_DIR=$PWD/app/seeds
export APP_TMP=/tmp/render-tunnel-smoke
rm -rf "$APP_TMP" /tmp/lists
sh app/start.sh > /tmp/render-tunnel-smoke.log 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null; pkill -f "core -d /tmp" 2>/dev/null; pkill -f "edge run" 2>/dev/null; true' EXIT
sleep 4
echo "--- cover page ---"
curl -s -o /dev/null -w 'GET / -> %{http_code}\n' http://127.0.0.1:18080/
echo "--- feed structure ---"
curl -s http://127.0.0.1:18080/feed-$FEED_TOKEN | base64 -d | sed -E 's/[0-9a-f-]{36}/<UUID>/g'
echo "--- ws path plain GET (expect 4xx, not 404) ---"
curl -s -o /dev/null -w 'GET JP_WS_PATH -> %{http_code}\n' http://127.0.0.1:18080$JP_WS_PATH
curl -s -o /dev/null -w 'GET US_WS_PATH -> %{http_code}\n' http://127.0.0.1:18080$US_WS_PATH
echo "--- config validation ---"
SAFE_PATHS=/tmp/lists "$CORE_BIN" -t -d /tmp -f "$APP_TMP/core.yaml" 2>&1 | tail -2
"$EDGE_BIN" validate --config "$APP_TMP/edge.conf" --adapter caddyfile 2>&1 | tail -2
echo "smoke test done"
