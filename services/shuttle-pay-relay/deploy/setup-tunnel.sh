#!/usr/bin/env bash
set -euo pipefail

# Outbound Cloudflare Quick Tunnel setup for container/sandbox environments
# without public 80/443 inbound access (e.g. managed Xiaodou container).
# No root privileges required.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BIN_DIR="${HOME}/.local/bin"
mkdir -p "${BIN_DIR}"
export PATH="${BIN_DIR}:${PATH}"

find_node() {
  if command -v node >/dev/null 2>&1; then
    command -v node
    return 0
  fi
  for candidate in /usr/local/bin/node /usr/bin/node "$HOME"/.nvm/versions/node/*/bin/node "$HOME"/.fnm/node-versions/*/installation/bin/node; do
    if [[ -x "${candidate}" ]]; then
      echo "${candidate}"
      return 0
    fi
  done
  return 1
}

NODE_BIN="$(find_node || true)"
if [[ -z "${NODE_BIN}" ]]; then
  echo "ERROR: Node.js (>=18) not found." >&2
  exit 1
fi

HOST="${HOST:-127.0.0.1}"

pick_port() {
  if [[ -n "${PORT:-}" ]]; then
    echo "${PORT}"
    return 0
  fi
  if [[ -f "${APP_DIR}/.env" ]]; then
    local existing_port
    existing_port="$(grep -E '^PORT=' "${APP_DIR}/.env" | tail -n1 | cut -d= -f2- | tr -d "\"' \r" || true)"
    if [[ -n "${existing_port}" ]]; then
      echo "${existing_port}"
      return 0
    fi
  fi
  for p in 18787 18788 18789 8787; do
    if ! ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}$"; then
      echo "${p}"
      return 0
    fi
  done
  echo "18787"
}

PORT="$(pick_port)"

gen_secret() {
  openssl rand -hex 24 2>/dev/null || "${NODE_BIN}" -e 'console.log(require("crypto").randomBytes(24).toString("hex"))'
}

# 1. Prepare .env (preserve existing secret unless ROTATE_SECRET=1)
if [[ ! -f "${APP_DIR}/.env" || "${ROTATE_SECRET:-0}" == "1" ]]; then
  RELAY_SECRET="${RELAY_SECRET:-$(gen_secret)}"
else
  RELAY_SECRET="$(grep -E '^RELAY_SECRET=' "${APP_DIR}/.env" | tail -n1 | cut -d= -f2- | tr -d "\"' \r" || true)"
  if [[ -z "${RELAY_SECRET}" ]]; then
    RELAY_SECRET="$(gen_secret)"
  fi
fi

write_env() {
  local pub_url="${1:-}"
  cat > "${APP_DIR}/.env" <<EOF
HOST=${HOST}
PORT=${PORT}
RELAY_SECRET=${RELAY_SECRET}
PUBLIC_BASE_URL=${pub_url}
TTL_SECONDS=600
EOF
  chmod 600 "${APP_DIR}/.env"
}

write_env ""

echo "=== [1/4] Running unit tests ==="
(cd "${APP_DIR}" && "${NODE_BIN}" --test test.mjs)

# 2. Ensure cloudflared binary exists (download to ~/.local/bin if missing)
echo "=== [2/4] Ensuring cloudflared binary ==="
if ! command -v cloudflared >/dev/null 2>&1; then
  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64|amd64) CF_ARCH="amd64" ;;
    aarch64|arm64) CF_ARCH="arm64" ;;
    *)
      echo "ERROR: Unsupported architecture: ${ARCH}" >&2
      exit 1
      ;;
  esac
  CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}"
  echo "Downloading cloudflared (${CF_ARCH})..."
  curl -fSL --max-time 60 "${CF_URL}" -o "${BIN_DIR}/cloudflared"
  chmod +x "${BIN_DIR}/cloudflared"
fi
CLOUDFLARED_BIN="$(command -v cloudflared)"
echo "Using cloudflared: ${CLOUDFLARED_BIN}"

# 3. Start cloudflared quick tunnel (http2 avoids container UDP/QUIC blocks)
echo "=== [3/4] Starting Cloudflare Quick Tunnel -> http://${HOST}:${PORT} ==="
CF_LOG="${APP_DIR}/cloudflared.log"
pkill -f "cloudflared.*127\.0\.0\.1:${PORT}" 2>/dev/null || true
pkill -f "cloudflared.*--url http://${HOST}:${PORT}" 2>/dev/null || true
rm -f "${CF_LOG}"

nohup "${CLOUDFLARED_BIN}" tunnel --no-autoupdate --protocol http2 --url "http://${HOST}:${PORT}" > "${CF_LOG}" 2>&1 &
CF_PID=$!

PUBLIC_URL=""
for _ in $(seq 1 30); do
  if [[ -f "${CF_LOG}" ]]; then
    PUBLIC_URL="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "${CF_LOG}" | head -n1 || true)"
    if [[ -n "${PUBLIC_URL}" ]]; then
      break
    fi
  fi
  if ! kill -0 "${CF_PID}" 2>/dev/null; then
    echo "ERROR: cloudflared exited early. Log:" >&2
    tail -n 30 "${CF_LOG}" >&2 || true
    exit 1
  fi
  sleep 1
done

if [[ -z "${PUBLIC_URL}" ]]; then
  echo "ERROR: Timed out waiting for trycloudflare.com URL. Log:" >&2
  tail -n 30 "${CF_LOG}" >&2 || true
  exit 1
fi

echo "Tunnel URL acquired: ${PUBLIC_URL} (PID ${CF_PID})"

# Write PUBLIC_BASE_URL into .env and start/restart shuttle-pay-relay
write_env "${PUBLIC_URL}"
pkill -f "${APP_DIR}/server.mjs" 2>/dev/null || true
sleep 0.5
nohup "${NODE_BIN}" "${APP_DIR}/server.mjs" > "${APP_DIR}/shuttle-pay-relay.log" 2>&1 &
NODE_PID=$!
echo "Started shuttle-pay-relay (PID ${NODE_PID}) on http://${HOST}:${PORT}"
sleep 1

# 4. Verify local + public tunnel
echo "=== [4/4] Verifying local and public HTTPS tunnel ==="
bash "${SCRIPT_DIR}/verify-relay.sh" "http://${HOST}:${PORT}" "${RELAY_SECRET}"

PUB_OK=0
for attempt in 1 2 3 4 5; do
  echo "Public verify attempt ${attempt}/5..."
  if bash "${SCRIPT_DIR}/verify-relay.sh" "${PUBLIC_URL}" "${RELAY_SECRET}"; then
    PUB_OK=1
    break
  fi
  sleep 3
done

if [[ "${PUB_OK}" != "1" ]]; then
  echo "WARN: Public tunnel check did not pass inside container (could be container DNS/egress). Test from phone/external network directly." >&2
fi

echo ""
echo "=========================================="
echo " iOS App「设置 -> 支付中转」配置信息（隧道测试）"
echo "------------------------------------------"
echo " 公网 HTTPS 地址: ${PUBLIC_URL}"
echo " 访问密钥: ${RELAY_SECRET}"
echo " 本地后端: http://${HOST}:${PORT} (PID ${NODE_PID})"
echo " 隧道进程: cloudflared (PID ${CF_PID})"
echo "=========================================="
