#!/usr/bin/env bash
# Download the official Cilium/Hubble Grafana dashboards for the pinned Cilium
# version and wrap each JSON in a ConfigMap labeled grafana_dashboard=1 so the
# kube-prometheus-stack Grafana sidecar auto-imports them.
set -euo pipefail

CILIUM_VERSION="${CILIUM_VERSION:-1.17.4}"
NAMESPACE="${DASHBOARD_NAMESPACE:-monitoring}"
BASE="https://raw.githubusercontent.com/cilium/cilium/v${CILIUM_VERSION}/examples/kubernetes/addons/prometheus/files/grafana-dashboards"

DASHBOARDS=(
  cilium-dashboard.json
  cilium-operator-dashboard.json
  hubble-dashboard.json
  hubble-l7-http-metrics-by-workload.json
)

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for d in "${DASHBOARDS[@]}"; do
  name="cilium-grafana-${d%.json}"
  url="${BASE}/${d}"
  echo "==> Fetching ${d}"
  if ! curl -fsSL "${url}" -o "${tmp}/${d}"; then
    echo "    WARN: could not download ${url} — skipping"
    continue
  fi
  # Recreate the ConfigMap idempotently, then label it for the Grafana sidecar.
  kubectl create configmap "${name}" \
    --namespace "${NAMESPACE}" \
    --from-file="${d}=${tmp}/${d}" \
    --dry-run=client -o yaml | kubectl apply -f -
  kubectl label configmap "${name}" \
    --namespace "${NAMESPACE}" \
    grafana_dashboard=1 --overwrite
done

echo "==> Dashboards imported into namespace '${NAMESPACE}'."
