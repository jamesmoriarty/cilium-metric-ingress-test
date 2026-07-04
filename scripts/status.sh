#!/usr/bin/env bash
# Quick end-to-end health check of the stack.
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-cilium-demo}"
log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }

log "Cilium / Hubble pods"
kubectl -n kube-system get pods -l 'k8s-app in (cilium, hubble-relay, hubble-ui)' -o wide || true
kubectl -n kube-system get pods -l 'name=cilium-operator' -o wide || true

log "Monitoring pods"
kubectl -n monitoring get pods

log "Demo workload"
kubectl -n demo get pods,svc,gateway,httproute 2>/dev/null || echo "  (not deployed yet — run 'make deploy')"

log "Gateway reachability (host :8080 -> Envoy)"
code="$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/ || echo ERR)"
echo "  curl http://localhost:8080/ -> ${code}"

log "Hubble metrics endpoint (sample)"
# The hubble metrics server doesn't bind localhost inside the agent container, so
# scrape it via the hubble-metrics Service with a short-lived port-forward.
kubectl -n kube-system port-forward svc/hubble-metrics 19965:9965 >/dev/null 2>&1 &
pf=$!
sleep 3
curl -s --max-time 5 http://localhost:19965/metrics 2>/dev/null \
  | grep -E "^hubble_(flows_processed_total|http_requests_total)" | head -n 5 \
  || echo "  (hubble metrics not available yet — send some traffic and retry)"
kill "$pf" 2>/dev/null || true
