#!/usr/bin/env bash
# Import Grafana dashboards as ConfigMaps labeled grafana_dashboard=1 so the
# kube-prometheus-stack Grafana sidecar auto-loads them.
#
#   * Upstream Cilium/Hubble dashboards are downloaded from the Cilium repo.
#     NOTE: the copies under examples/.../grafana-dashboards/ are SYMLINKS, so
#     raw.githubusercontent returns the link target text instead of JSON. We fetch
#     the real files under install/kubernetes/cilium/files/**/dashboards/ instead.
#   * The dashboards reference their datasource as "${DS_PROMETHEUS}" (a Grafana
#     import-time input). Sidecar-loaded dashboards are not imported through the UI,
#     so that variable never resolves — we substitute it with the provisioned
#     Prometheus datasource uid ("prometheus") to make the panels render.
#   * Local dashboards in dashboards/local/*.json are imported as-is.
set -euo pipefail

CILIUM_VERSION="${CILIUM_VERSION:-1.17.4}"
NAMESPACE="${DASHBOARD_NAMESPACE:-monitoring}"
PROM_DS_UID="${PROM_DS_UID:-prometheus}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RAW="https://raw.githubusercontent.com/cilium/cilium/v${CILIUM_VERSION}/install/kubernetes/cilium/files"

# Real (non-symlink) upstream dashboard paths.
UPSTREAM=(
  "cilium-agent/dashboards/cilium-dashboard.json"
  "cilium-operator/dashboards/cilium-operator-dashboard.json"
  "hubble/dashboards/hubble-dashboard.json"
  "hubble/dashboards/hubble-l7-http-metrics-by-workload.json"
)

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

apply_dashboard() {
  # $1 = configmap name, $2 = json file (already datasource-substituted).
  # Server-side apply avoids kubectl's last-applied annotation, which would exceed
  # the 262144-byte metadata limit for large dashboards. The grafana_dashboard label
  # is folded in locally so the Grafana sidecar picks the ConfigMap up.
  kubectl create configmap "$1" --namespace "$NAMESPACE" \
    --from-file="$(basename "$2")=$2" --dry-run=client -o yaml \
    | kubectl label --local -f - grafana_dashboard=1 -o yaml \
    | kubectl apply --server-side --force-conflicts -f -
}

echo "==> Upstream Cilium/Hubble dashboards"
for path in "${UPSTREAM[@]}"; do
  file="$(basename "$path")"
  if ! curl -fsSL "${RAW}/${path}" -o "${tmp}/${file}"; then
    echo "    WARN: could not download ${path} — skipping"; continue
  fi
  # sanity check: must be JSON, not a stray symlink path
  if ! head -c1 "${tmp}/${file}" | grep -q '{'; then
    echo "    WARN: ${file} is not JSON (got: $(head -c60 "${tmp}/${file}")) — skipping"; continue
  fi
  sed "s/\${DS_PROMETHEUS}/${PROM_DS_UID}/g" "${tmp}/${file}" > "${tmp}/sub-${file}"
  echo "    ${file}"
  apply_dashboard "cilium-grafana-${file%.json}" "${tmp}/sub-${file}"
done

echo "==> Local dashboards (dashboards/local/*.json)"
shopt -s nullglob
for f in "${REPO_DIR}"/dashboards/local/*.json; do
  file="$(basename "$f")"
  sed "s/\${DS_PROMETHEUS}/${PROM_DS_UID}/g" "$f" > "${tmp}/local-${file}"
  echo "    ${file}"
  apply_dashboard "cilium-grafana-${file%.json}" "${tmp}/local-${file}"
done
shopt -u nullglob

echo "==> Dashboards imported into namespace '${NAMESPACE}'."
