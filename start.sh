#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
PORT="${PORT:-8890}"
LAN_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "127.0.0.1")

echo "=========================================="
echo "🎬 RecapFlow MM Studio Starting..."
echo "💻 Mac / Desktop : http://127.0.0.1:${PORT}"
echo "📱 Phone (Wi-Fi) : http://${LAN_IP}:${PORT}"
echo "=========================================="

if [[ "${1:-}" == "--public" ]]; then
  .venv/bin/uvicorn app.main:app --host 0.0.0.0 --port "${PORT}" &
  SERVER_PID=$!
  trap "kill ${SERVER_PID} 2>/dev/null || true" EXIT
  sleep 2
  echo "🌍 Starting Public HTTPS Link via Cloudflare Tunnel..."
  cloudflared tunnel --url "http://127.0.0.1:${PORT}"
else
  exec .venv/bin/uvicorn app.main:app --host 0.0.0.0 --port "${PORT}"
fi
