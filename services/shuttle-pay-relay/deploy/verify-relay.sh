#!/usr/bin/env bash
set -euo pipefail

# Verify shuttle-pay-relay endpoints (health, auth rejection, auth ping, one-time create & non-consuming GET)
# Usage: bash verify-relay.sh <BASE_URL> <RELAY_SECRET>

BASE_URL="${1:-}"
RELAY_SECRET="${2:-}"

if [[ -z "${BASE_URL}" || -z "${RELAY_SECRET}" ]]; then
  echo "Usage: bash verify-relay.sh <BASE_URL> <RELAY_SECRET>" >&2
  exit 1
fi

BASE_URL="${BASE_URL%/}"

echo "[check] GET ${BASE_URL}/health"
HEALTH="$(curl -fsS --max-time 8 "${BASE_URL}/health")"
echo "  -> ${HEALTH}"
grep -q '"ok":true' <<< "${HEALTH}"

echo "[check] POST ${BASE_URL}/ping without auth (expect 401)"
UNAUTH_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 -X POST "${BASE_URL}/ping")"
if [[ "${UNAUTH_CODE}" != "401" ]]; then
  echo "ERROR: Expected 401 for unauthenticated /ping, got ${UNAUTH_CODE}" >&2
  exit 1
fi
echo "  -> HTTP 401 (OK)"

echo "[check] POST ${BASE_URL}/ping with Bearer secret (expect 200)"
PING="$(curl -fsS --max-time 8 -X POST "${BASE_URL}/ping" -H "Authorization: Bearer ${RELAY_SECRET}")"
echo "  -> ${PING}"
grep -q '"ok":true' <<< "${PING}"

echo "[check] POST ${BASE_URL}/create + GET /pay/<token> (non-consuming)"
CREATE_RESP="$(curl -fsS --max-time 8 -X POST "${BASE_URL}/create" \
  -H "Authorization: Bearer ${RELAY_SECRET}" \
  -H "Content-Type: application/json" \
  -d '{"paymentUrl":"https://pay.bucm.edu.cn/PayPreService/showselect","formData":{"partnerid":"TEST","jsonData":"{}","sign":"SIG"}}')"
echo "  -> ${CREATE_RESP}"
PAY_URL="$(node -e 'const d = JSON.parse(process.argv[1]); console.log(d.url || "");' "${CREATE_RESP}")"
if [[ -z "${PAY_URL}" ]]; then
  echo "ERROR: /create did not return a valid url" >&2
  exit 1
fi

# Verify GET works twice (preview does not consume token)
PAY_PATH="${PAY_URL#http://}"
PAY_PATH="${PAY_PATH#https://}"
PAY_PATH="/${PAY_PATH#*/}"
GET1_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "${BASE_URL}${PAY_PATH}")"
GET2_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "${BASE_URL}${PAY_PATH}")"
if [[ "${GET1_CODE}" != "200" || "${GET2_CODE}" != "200" ]]; then
  echo "ERROR: Expected 200/200 on non-consuming GET, got ${GET1_CODE}/${GET2_CODE}" >&2
  exit 1
fi
echo "  -> GET ${PAY_PATH} returned 200 twice (non-consuming OK)"
echo "ALL CHECKS PASSED for ${BASE_URL}"
