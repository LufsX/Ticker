#!/bin/bash
# Bench: launch the bundled app, let it idle, report size / RSS / CPU / wakeups.
#
# Usage: Scripts/bench.sh [seconds]   (default 60)
set -uo pipefail

SECONDS_TO_RUN="${1:-60}"
APP="Ticker.app"
PID=""

cleanup() {
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
}
trap cleanup EXIT

if [ ! -d "$APP" ]; then
    echo "bench: $APP missing, run 'make bundle' first" >&2
    exit 1
fi

pkill -x Ticker 2>/dev/null
sleep 0.3

open -n --env "TICKER_CONFIG=${TICKER_CONFIG:-$PWD/.build/bench-config.json}" "./$APP" || { echo "bench: failed to open app" >&2; exit 1; }
sleep 1
for _ in $(seq 1 30); do
    PID=$(pgrep -x Ticker | head -1)
    [ -n "$PID" ] && break
    sleep 0.2
done
if [ -z "$PID" ]; then
    echo "bench: app did not start" >&2
    exit 1
fi

echo "bench: pid=$PID, sampling for ${SECONDS_TO_RUN}s ..."
clang Scripts/usage.c -o .build/usage || exit 1
.build/usage "$PID" "$SECONDS_TO_RUN" || exit 1
du -sk "$APP"
