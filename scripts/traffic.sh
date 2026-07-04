#!/usr/bin/env bash
# Host-side traffic through the Cilium Gateway (Kind maps host :8080 -> Envoy :8080).
# Sends a mix of requests so the Hubble dashboards show varied activity.
set -euo pipefail

URL="${GATEWAY_URL:-http://localhost:8080}"
COUNT="${COUNT:-0}"   # 0 = run forever
PATHS=(/ /healthz /version /headers /status/200 /status/404 /delay/1)

echo "Sending HTTP traffic to ${URL} through the Cilium Gateway (Ctrl-C to stop)..."
i=0
while :; do
  for p in "${PATHS[@]}"; do
    code="$(curl -s -o /dev/null -w '%{http_code}' "${URL}${p}" || echo "ERR")"
    printf '%s -> %s\n' "${p}" "${code}"
  done
  i=$((i + 1))
  if [ "${COUNT}" -ne 0 ] && [ "${i}" -ge "${COUNT}" ]; then
    break
  fi
  sleep 1
done
