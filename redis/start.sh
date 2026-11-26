#!/bin/sh
set -eu
: "${REDIS_PASSWORD:?REDIS_PASSWORD is required}"

redis-server --port 6379 --bind 0.0.0.0 --protected-mode no \
  --requirepass "$REDIS_PASSWORD" \
  --maxmemory "${REDIS_CACHE_MAXMEMORY:-128mb}" --maxmemory-policy allkeys-lru \
  --save "" --appendonly no &
CACHE_PID=$!

redis-server --port 6380 --bind 0.0.0.0 --protected-mode no \
  --requirepass "$REDIS_PASSWORD" \
  --maxmemory "${REDIS_QUEUE_MAXMEMORY:-192mb}" --maxmemory-policy noeviction \
  --save "" --appendonly no &
QUEUE_PID=$!

# If either process exits, stop the container so Render restarts it.
trap 'kill $CACHE_PID $QUEUE_PID 2>/dev/null' TERM INT
while kill -0 $CACHE_PID 2>/dev/null && kill -0 $QUEUE_PID 2>/dev/null; do sleep 5; done
echo "A redis process exited; shutting down." >&2
kill $CACHE_PID $QUEUE_PID 2>/dev/null || true
exit 1
