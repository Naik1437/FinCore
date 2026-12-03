#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?PostgreSQL URL required}"
: "${MIGRATION_DATABASE_URL:?Migration URL required}"
: "${ANALYTICS_DATABASE_URL:?Analytics URL required}"
: "${JWT_SECRET:?JWT secret required}"
: "${JWT_REFRESH_SECRET:?Refresh secret required}"
: "${WEBHOOK_SECRET:?Webhook secret required}"
: "${ANALYTICS_SERVICE_TOKEN:?Service token required}"
export PORT="${PORT:-10000}" REDIS_HOST=127.0.0.1 REDIS_PORT=6379 REDIS_URL=redis://127.0.0.1:6379/0
export ANALYTICS_SERVICE_URL=http://127.0.0.1:8000 INTERNAL_API_URL=http://127.0.0.1:4000
export CORS_ORIGIN="${RENDER_EXTERNAL_URL:-http://localhost:10000}" DISABLE_EXTERNAL_SANDBOXES=true DEMO_PERSONAS_ENABLED=false
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=96}"
(cd apps/api && DATABASE_URL="$MIGRATION_DATABASE_URL" node dist/db/migrate.js)
unset MIGRATION_DATABASE_URL
pids=()
cleanup(){ trap - EXIT; for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; wait || true; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
redis-server --bind 127.0.0.1 --save "" --appendonly no --maxmemory 24mb --maxmemory-policy noeviction & pids+=($!)
(cd /srv/analytics && DATABASE_URL="$ANALYTICS_DATABASE_URL" DATABASE_POOL_SIZE=2 DATABASE_MAX_OVERFLOW=1 /opt/python/bin/uvicorn app.main:app --host 127.0.0.1 --port 8000) & pids+=($!)
PORT=4000 DB_POOL_MAX=3 node apps/api/dist/index.js & pids+=($!)
DB_POOL_MAX=2 node apps/api/dist/worker.js & pids+=($!)
(cd apps/web && node ../../node_modules/next/dist/bin/next start --hostname 127.0.0.1 --port 3000) & pids+=($!)
for uri in http://127.0.0.1:8000/health/ready http://127.0.0.1:4000/health/ready http://127.0.0.1:3000/; do
  ready=false
  for i in $(seq 1 90); do
    for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null || { echo "A required service stopped during startup"; exit 1; }; done
    if curl -fs --max-time 5 "$uri" >/dev/null; then ready=true; break; fi
    sleep 1
  done
  [[ "$ready" == true ]] || exit 1
done
caddy run --config docker/Caddyfile.render --adapter caddyfile & pids+=($!)
wait -n "${pids[@]}"
exit 1
