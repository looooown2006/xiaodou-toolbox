#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
NODE_BIN="$(command -v node || true)"

if [[ -z "${NODE_BIN}" ]]; then
  echo "ERROR: node (>=18) not found in PATH." >&2
  exit 1
fi

NODE_MAJOR="$("${NODE_BIN}" -p 'Number(process.versions.node.split(".")[0])')"
if (( NODE_MAJOR < 18 )); then
  echo "ERROR: Node.js >= 18 required, found $("${NODE_BIN}" -v)." >&2
  exit 1
fi

PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-}"
PORT="${PORT:-8787}"
HOST="${HOST:-127.0.0.1}"

if [[ ! -f "${APP_DIR}/.env" ]]; then
  RELAY_SECRET="${RELAY_SECRET:-$(openssl rand -hex 24 2>/dev/null || "${NODE_BIN}" -e 'console.log(require("crypto").randomBytes(24).toString("hex"))')}"
  cat > "${APP_DIR}/.env" <<EOF
HOST=${HOST}
PORT=${PORT}
RELAY_SECRET=${RELAY_SECRET}
PUBLIC_BASE_URL=${PUBLIC_BASE_URL}
TTL_SECONDS=600
EOF
  chmod 600 "${APP_DIR}/.env"
  echo "Created ${APP_DIR}/.env"
else
  echo "Keeping existing ${APP_DIR}/.env"
fi

echo "Running unit tests..."
(cd "${APP_DIR}" && "${NODE_BIN}" --test test.mjs)

if command -v systemctl >/dev/null 2>&1 && [[ -d /etc/systemd/system ]]; then
  SERVICE_FILE="/etc/systemd/system/shuttle-pay-relay.service"
  sed \
    -e "s|__INSTALL_DIR__|${APP_DIR}|g" \
    -e "s|__NODE_BIN__|${NODE_BIN}|g" \
    "${SCRIPT_DIR}/shuttle-pay-relay.service" > "${SERVICE_FILE}"
  systemctl daemon-reload
  systemctl enable --now shuttle-pay-relay
  systemctl status shuttle-pay-relay --no-pager -l || true
else
  echo "systemd not available; start manually with: cd ${APP_DIR} && ${NODE_BIN} server.mjs"
fi

echo ""
echo "=== Local health check ==="
sleep 1
curl -fsS "http://${HOST}:${PORT}/health" && echo ""
