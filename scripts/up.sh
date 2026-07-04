#!/usr/bin/env bash
# Stand up the whole stack from an empty cluster. Ordering matters (see README):
#   1. create Kind cluster (no CNI, no kube-proxy)
#   2. install Gateway API CRDs (Cilium requires them present before it starts)
#   3. install Cilium (CNI + gateway API + hubble metrics, serviceMonitors OFF)
#   4. install kube-prometheus-stack (brings Prometheus Operator CRDs + Prometheus + Grafana)
#   5. helm upgrade Cilium to create ServiceMonitors now that the CRDs exist
#   6. import Cilium/Hubble Grafana dashboards
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-cilium-demo}"
CILIUM_VERSION="${CILIUM_VERSION:-1.17.4}"
KPS_VERSION="${KPS_VERSION:-72.6.2}"
GATEWAY_API_VERSION="${GATEWAY_API_VERSION:-v1.2.0}"

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }

require() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "ERROR: '$1' is required but not installed. $2" >&2
    exit 1
  }
}

log "Checking prerequisites"
require docker "Install Docker Desktop."
require kind "brew install kind"
require kubectl "brew install kubectl"
require helm "brew install helm"

log "Creating Kind cluster '${CLUSTER_NAME}'"
if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  echo "Cluster '${CLUSTER_NAME}' already exists — skipping create."
else
  kind create cluster --name "${CLUSTER_NAME}" --config "${REPO_DIR}/kind/cluster.yaml"
fi
kubectl config use-context "kind-${CLUSTER_NAME}"

# kube-proxy is disabled, so Cilium must reach the API server directly. Use the
# control-plane container's IP on the internal Kind docker network.
API_HOST="$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' "${CLUSTER_NAME}-control-plane")"
echo "API server host for Cilium: ${API_HOST}:6443"

log "Installing Gateway API ${GATEWAY_API_VERSION} CRDs (required before Cilium starts)"
GW_CRD_BASE="https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/${GATEWAY_API_VERSION}/config/crd"
for crd in \
  standard/gateway.networking.k8s.io_gatewayclasses.yaml \
  standard/gateway.networking.k8s.io_gateways.yaml \
  standard/gateway.networking.k8s.io_httproutes.yaml \
  standard/gateway.networking.k8s.io_referencegrants.yaml \
  standard/gateway.networking.k8s.io_grpcroutes.yaml \
  experimental/gateway.networking.k8s.io_tlsroutes.yaml; do
  kubectl apply -f "${GW_CRD_BASE}/${crd}"
done

log "Adding/updating Helm repos"
helm repo add cilium https://helm.cilium.io >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update >/dev/null

log "Installing Cilium ${CILIUM_VERSION} (CNI + gateway API + hubble)"
helm upgrade --install cilium cilium/cilium \
  --version "${CILIUM_VERSION}" \
  --namespace kube-system \
  -f "${REPO_DIR}/cilium/values-base.yaml" \
  --set k8sServiceHost="${API_HOST}" \
  --set k8sServicePort=6443 \
  --wait --timeout 5m

log "Waiting for Cilium to be ready"
kubectl -n kube-system rollout status ds/cilium --timeout=5m
kubectl -n kube-system rollout status deploy/cilium-operator --timeout=5m

log "Installing kube-prometheus-stack ${KPS_VERSION} (Prometheus + Grafana + CRDs)"
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version "${KPS_VERSION}" \
  --namespace monitoring --create-namespace \
  -f "${REPO_DIR}/monitoring/kube-prometheus-stack-values.yaml" \
  --wait --timeout 8m

log "Enabling Cilium ServiceMonitors (CRDs now exist)"
helm upgrade cilium cilium/cilium \
  --version "${CILIUM_VERSION}" \
  --namespace kube-system \
  --reuse-values \
  -f "${REPO_DIR}/cilium/values-servicemonitor.yaml" \
  --wait --timeout 5m

log "Importing Cilium/Hubble Grafana dashboards"
"${REPO_DIR}/dashboards/fetch-dashboards.sh"

log "Done. Next: 'make deploy' to add the HTTP workload, then 'make dashboards'."
