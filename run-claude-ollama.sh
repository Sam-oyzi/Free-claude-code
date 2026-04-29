#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_DIR="$(cd "$ROOT_DIR/.." && pwd)"
CLAUDE_BIN="${CLAUDE_BIN:-$WORKSPACE_DIR/.npm-global/bin/claude}"
OLLAMA_PORT="${OLLAMA_PORT:-11434}"
PROXY_PORT="${PROXY_PORT:-8082}"
OLLAMA_HOST="${OLLAMA_HOST:-127.0.0.1}"
PROXY_HOST="${PROXY_HOST:-127.0.0.1}"
LOG_DIR="$ROOT_DIR/.run"

mkdir -p "$LOG_DIR"

kill_port() {
  local port="$1"
  local pids
  pids="$(lsof -ti tcp:"$port" || true)"
  if [[ -n "$pids" ]]; then
    echo "Stopping listeners on port $port: $pids"
    kill $pids || true
    sleep 1
  fi
}

wait_for_http() {
  local url="$1"
  local attempts="${2:-30}"
  local delay="${3:-1}"
  for ((i = 1; i <= attempts; i++)); do
    if curl -fsS "$url" >/dev/null 2>&1; then
      return 0
    fi
    sleep "$delay"
  done
  return 1
}

wait_for_proxy() {
  local url="$1"
  local attempts="${2:-30}"
  local delay="${3:-1}"
  local status
  for ((i = 1; i <= attempts; i++)); do
    status="$(curl -s -o /dev/null -w '%{http_code}' "$url" || true)"
    if [[ "$status" == "200" || "$status" == "204" || "$status" == "401" ]]; then
      return 0
    fi
    sleep "$delay"
  done
  return 1
}

if [[ ! -x "$CLAUDE_BIN" ]]; then
  echo "Claude binary not found at: $CLAUDE_BIN" >&2
  echo "Install it first with:" >&2
  echo "  npm install -g @anthropic-ai/claude-code --prefix $WORKSPACE_DIR/.npm-global" >&2
  exit 1
fi

kill_port "$PROXY_PORT"
kill_port "$OLLAMA_PORT"

echo "Starting Ollama on $OLLAMA_HOST:$OLLAMA_PORT"
nohup ollama serve >"$LOG_DIR/ollama.log" 2>&1 &

if ! wait_for_http "http://$OLLAMA_HOST:$OLLAMA_PORT/api/tags" 20 1; then
  echo "Ollama did not become ready. Check $LOG_DIR/ollama.log" >&2
  exit 1
fi

echo "Starting proxy on $PROXY_HOST:$PROXY_PORT"
cd "$ROOT_DIR"
nohup python3 -m uv run uvicorn server:app --host 0.0.0.0 --port "$PROXY_PORT" >"$LOG_DIR/proxy.log" 2>&1 &

if ! wait_for_proxy "http://$PROXY_HOST:$PROXY_PORT/" 20 1; then
  echo "Proxy did not become ready. Check $LOG_DIR/proxy.log" >&2
  exit 1
fi

export ANTHROPIC_AUTH_TOKEN="${ANTHROPIC_AUTH_TOKEN:-freecc}"
export ANTHROPIC_BASE_URL="${ANTHROPIC_BASE_URL:-http://$PROXY_HOST:$PROXY_PORT}"

echo "Logs:"
echo "  Ollama: $LOG_DIR/ollama.log"
echo "  Proxy:  $LOG_DIR/proxy.log"
echo "Launching Claude with:"
echo "  ANTHROPIC_BASE_URL=$ANTHROPIC_BASE_URL"

exec "$CLAUDE_BIN"
