#!/usr/bin/env bash
# Port-forward the observability UIs and print how to reach them.
#   Grafana     -> http://localhost:3000  (admin / admin)
#   Prometheus  -> http://localhost:9090
#   Hubble UI   -> http://localhost:12000
set -euo pipefail

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

log "Grafana    http://localhost:3000  (admin / admin)"
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80 >/dev/null 2>&1 &
pids+=($!)

log "Prometheus http://localhost:9090"
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 >/dev/null 2>&1 &
pids+=($!)

log "Hubble UI  http://localhost:12000"
kubectl -n kube-system port-forward svc/hubble-ui 12000:80 >/dev/null 2>&1 &
pids+=($!)

echo
echo "Port-forwards running. Press Ctrl-C to stop."
wait
