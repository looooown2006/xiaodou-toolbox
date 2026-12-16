#!/usr/bin/env bash
set -euo pipefail

# One-shot setup script for Xiaodou (AI agent running on cloud VPS)
# Deploys shuttle-pay-relay + reverse proxy HTTPS + end-to-end verification.
# Safe to re-run; never overwrites existing unrelated Caddy/Nginx sites or .env secrets.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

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
  echo "ERROR: Node.js (>=18) not found. Please install Node.js 18+ first." >&2
  exit 1
fi

NODE_MAJOR="$("${NODE_BIN}" -p 'Number(process.versions.node.split(".")[0])')"
if (( NODE_MAJOR < 18 )); then
  echo "ERROR: Node.js >= 18 required, found $("${NODE_BIN}" -v)." >&2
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

detect_public_ip() {
  local ip=""
  for url in "https://api.ipify.org" "https://ifconfig.me/ip" "https://ip.sb"; do
    ip="$(curl -4 -fsS --max-time 4 "${url}" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "${ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "${ip}"
      return 0
    fi
  done
  return 1
}

DOMAIN="${DOMAIN:-}"
PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-}"

if [[ -z "${PUBLIC_BASE_URL}" && -f "${APP_DIR}/.env" ]]; then
  PUBLIC_BASE_URL="$(grep -E '^PUBLIC_BASE_URL=' "${APP_DIR}/.env" | tail -n1 | cut -d= -f2- | tr -d "\"' \r" || true)"
fi

if [[ -n "${PUBLIC_BASE_URL}" && -z "${DOMAIN}" ]]; then
  DOMAIN="${PUBLIC_BASE_URL#https://}"
  DOMAIN="${DOMAIN#http://}"
  DOMAIN="${DOMAIN%%/*}"
fi

if [[ -z "${DOMAIN}" ]]; then
  PUB_IP="$(detect_public_ip || true)"
  if [[ -z "${PUB_IP}" ]]; then
    echo "ERROR: Could not detect public IPv4. Re-run with DOMAIN=pay.yourdomain.com." >&2
    exit 1
  fi
  DOMAIN="${PUB_IP//./-}.sslip.io"
  echo "No DOMAIN provided; using zero-config sslip.io domain: ${DOMAIN}"
fi

PUBLIC_BASE_URL="https://${DOMAIN}"

# 1. Create or update .env safely without overwriting existing RELAY_SECRET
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
  # Preserve RELAY_SECRET, ensure PUBLIC_BASE_URL is set
  RELAY_SECRET="$(grep -E '^RELAY_SECRET=' "${APP_DIR}/.env" | tail -n1 | cut -d= -f2- | tr -d "\"' \r" || true)"
  if [[ -z "${RELAY_SECRET}" ]]; then
    RELAY_SECRET="$(openssl rand -hex 24 2>/dev/null || "${NODE_BIN}" -e 'console.log(require("crypto").randomBytes(24).toString("hex"))')"
    echo "RELAY_SECRET=${RELAY_SECRET}" >> "${APP_DIR}/.env"
  fi
  if grep -qE '^PUBLIC_BASE_URL=' "${APP_DIR}/.env"; then
    sed -i.bak "s|^PUBLIC_BASE_URL=.*|PUBLIC_BASE_URL=${PUBLIC_BASE_URL}|" "${APP_DIR}/.env" && rm -f "${APP_DIR}/.env.bak"
  else
    echo "PUBLIC_BASE_URL=${PUBLIC_BASE_URL}" >> "${APP_DIR}/.env"
  fi
  chmod 600 "${APP_DIR}/.env"
  echo "Updated ${APP_DIR}/.env (kept existing RELAY_SECRET)"
fi

# 2. Run unit tests
echo "=== [1/4] Running shuttle-pay-relay unit tests ==="
(cd "${APP_DIR}" && "${NODE_BIN}" --test test.mjs)

# 3. Install and start Node service
echo "=== [2/4] Starting shuttle-pay-relay service on ${HOST}:${PORT} ==="
if command -v systemctl >/dev/null 2>&1 && [[ -d /etc/systemd/system ]] && [[ "$(id -u)" -eq 0 ]]; then
  SERVICE_FILE="/etc/systemd/system/shuttle-pay-relay.service"
  sed \
    -e "s|__INSTALL_DIR__|${APP_DIR}|g" \
    -e "s|__NODE_BIN__|${NODE_BIN}|g" \
    "${SCRIPT_DIR}/shuttle-pay-relay.service" > "${SERVICE_FILE}"
  systemctl daemon-reload
  systemctl enable --now shuttle-pay-relay
  systemctl restart shuttle-pay-relay
else
  pkill -f "${APP_DIR}/server.mjs" 2>/dev/null || true
  nohup "${NODE_BIN}" "${APP_DIR}/server.mjs" > "${APP_DIR}/shuttle-pay-relay.log" 2>&1 &
  echo "Started without root systemd (PID $!), log: ${APP_DIR}/shuttle-pay-relay.log"
fi

sleep 1
curl -fsS "http://${HOST}:${PORT}/health" && echo ""

# 4. Configure HTTPS reverse proxy (Caddy preferred, then Nginx)
echo "=== [3/4] Configuring HTTPS reverse proxy for ${DOMAIN} ==="
PROXY_CONFIGURED="no"

if command -v caddy >/dev/null 2>&1 && [[ -f /etc/caddy/Caddyfile ]] && [[ "$(id -u)" -eq 0 ]]; then
  if ! grep -qF "${DOMAIN}" /etc/caddy/Caddyfile; then
    cp /etc/caddy/Caddyfile "/etc/caddy/Caddyfile.bak.$(date +%s)"
    cat >> /etc/caddy/Caddyfile <<EOF

# Added by xiaodou-toolbox/services/shuttle-pay-relay
${DOMAIN} {
    encode gzip
    reverse_proxy ${HOST}:${PORT}
}
EOF
  fi
  caddy validate --config /etc/caddy/Caddyfile
  systemctl reload caddy || systemctl restart caddy
  PROXY_CONFIGURED="caddy"
elif command -v nginx >/dev/null 2>&1 && [[ -d /etc/nginx/conf.d ]] && [[ "$(id -u)" -eq 0 ]]; then
  NGINX_CONF="/etc/nginx/conf.d/shuttle-pay-relay.conf"
  if [[ ! -f "${NGINX_CONF}" ]]; then
    cat > "${NGINX_CONF}" <<EOF
server {
    listen 80;
    server_name ${DOMAIN};

    location / {
        proxy_pass http://${HOST}:${PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_read_timeout 15s;
    }
}
EOF
  fi
  nginx -t && systemctl reload nginx
  if command -v certbot >/dev/null 2>&1; then
    certbot --nginx -d "${DOMAIN}" --non-interactive --agree-tos --register-unsafely-without-email --redirect || true
  else
    echo "NOTE: Nginx HTTP site added. Install certbot to enable HTTPS for ${DOMAIN}."
  fi
  PROXY_CONFIGURED="nginx"
else
  echo "NOTE: Neither root Caddy nor root Nginx was auto-configured."
  echo "Please expose http://${HOST}:${PORT} behind HTTPS at ${PUBLIC_BASE_URL} (see deploy/Caddyfile.example or deploy/nginx.conf.example)."
fi

# 5. End-to-end verification
echo "=== [4/4] Verifying relay ==="
bash "${SCRIPT_DIR}/verify-relay.sh" "http://${HOST}:${PORT}" "${RELAY_SECRET}"
if [[ "${PROXY_CONFIGURED}" != "no" ]]; then
  sleep 2
  if bash "${SCRIPT_DIR}/verify-relay.sh" "${PUBLIC_BASE_URL}" "${RELAY_SECRET}"; then
    echo "Public HTTPS verification PASSED."
  else
    echo "WARN: Public HTTPS check failed (check DNS A record, firewall/security group ports 80/443, and TLS cert issuance)." >&2
  fi
fi

echo ""
echo "=========================================="
echo " iOS App「设置 -> 支付中转」配置信息"
echo "------------------------------------------"
echo " 中转地址: ${PUBLIC_BASE_URL}"
echo " 访问密钥: ${RELAY_SECRET}"
echo " 本地后端: http://${HOST}:${PORT}"
echo " 反代方式: ${PROXY_CONFIGURED}"
echo "=========================================="
