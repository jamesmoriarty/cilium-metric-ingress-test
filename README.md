# Cilium + Hubble Metrics + Gateway API + Prometheus/Grafana

A self-contained, runnable local example that wires together the full Cilium observability stack:

- **Cilium** as the CNI (replacing Kind's default CNI and kube-proxy)
- **Hubble metrics** (flow / http / dns / drop / tcp …) exported to Prometheus
- **Cilium Gateway API** (the modern, non-frozen successor to Ingress) fronting an HTTP workload (podinfo)
- **Prometheus** scraping Cilium/Hubble metrics + **Grafana** with the Cilium/Hubble dashboards
- A **traffic generator** so the graphs actually move

Everything runs locally in Docker via [Kind](https://kind.sigs.k8s.io/). No cloud resources.

## TL;DR — spotting ingress/gateway traffic in the metrics

Traffic that enters through Cilium's L7 proxy (Ingress **or** Gateway API — they share one identity)
carries the reserved identity **`reserved:ingress`**, which has **no workload and no namespace**. So in
the Hubble HTTP metrics, **gateway-originated requests are the ones with an empty source**:

```promql
# requests that arrived via the gateway/ingress:
sum(rate(hubble_http_requests_total{source_workload="", reporter="server"}[5m]))
# vs. in-cluster callers, which report their own workload:
sum(rate(hubble_http_requests_total{source_workload!="", reporter="server"}[5m]))
```

Two labels do the work:

- **`source_workload=""` / `source_namespace=""`** — the L7 proxy is not a pod, so it has no workload.
  (With the `flow`/`tcp`/`drop`/`icmp` metrics you instead get the literal `source="reserved:ingress"`,
  because those use `sourceContext`; `httpV2` only supports `labelsContext`, which has no
  reserved-identity field — hence the empty-source trick for HTTP. See
  [Identifying gateway/ingress traffic](#identifying-gatewayingress-traffic-in-the-metrics).)
- **`reporter`** — *which* Envoy proxied the request, decided by where the L7 redirect is:
  an **ingress** L7 `CiliumNetworkPolicy` on the backend (this repo's `workload/l7-policy.yaml`) makes
  every inbound request show up as **`reporter="server"`**; the Gateway's own Envoy adds a
  **`reporter="client"`** view for gateway traffic. Deployments that apply L7 visibility on the
  **egress/client** side (the common tutorial pattern) and have no ingress policy only ever see
  `reporter="client"`. It's a datapath choice, not a metrics-config one.

## Prerequisites

`docker`, `kind`, `kubectl`, and `helm`. On macOS:

```bash
brew install kind kubectl helm   # docker via Docker Desktop
```

## Quickstart

```bash
make up          # cluster + Gateway API CRDs + Cilium + Prometheus + Grafana + dashboards (~5-8 min)
make deploy      # HTTP workload, gateway + HTTPRoute, L7 policy, in-cluster traffic generator
make dashboards  # port-forward Grafana / Prometheus / Hubble UI
```

Then, in another terminal:

```bash
make traffic     # drive HTTP traffic through the gateway from your host
curl http://localhost:8080/    # single request through the Cilium Gateway
```

Open:

| UI          | URL                     | Login        |
|-------------|-------------------------|--------------|
| Grafana     | http://localhost:3000   | admin / admin |
| Prometheus  | http://localhost:9090   | —            |
| Hubble UI   | http://localhost:12000  | —            |

In Grafana, look for the **Cilium Gateway / Ingress Activity** dashboard (bundled with this repo,
tag `gateway`), plus the upstream **Hubble** and **Hubble L7 HTTP Metrics by Workload** dashboards.

Tear down with `make down`.

## How it fits together

```
 host :8080 ─(kind extraPortMappings)─► node :8080 (Cilium Gateway Envoy)
                                              │  Gateway + HTTPRoute
                                              ▼
                                       Service podinfo (:9898)
                                              │  L7 CiliumNetworkPolicy
                                              ▼  → Envoy parses HTTP
                                        Hubble metrics (:9965)
                                              │  ServiceMonitor
                                              ▼
                                        Prometheus ──► Grafana
```

### Why the install order matters (`scripts/up.sh`)

1. **Kind cluster** with `disableDefaultCNI` + `kubeProxyMode: none` — no pod networking yet.
2. **Gateway API CRDs** are applied — Cilium requires them present at startup to run the Gateway controller.
3. **Cilium** installs next. Nothing else can schedule until the CNI is up. ServiceMonitors are
   left **off** because the Prometheus Operator CRDs don't exist yet.
4. **kube-prometheus-stack** installs — it brings the `ServiceMonitor`/`PodMonitor` CRDs plus
   Prometheus and Grafana. Its pods schedule now that Cilium provides networking.
5. **`helm upgrade` Cilium** to turn ServiceMonitors **on**, now that the CRDs exist. Prometheus is
   configured (`serviceMonitorSelectorNilUsesHelmValues: false`) to pick up Cilium's monitors from
   `kube-system`.
6. **Dashboards** are fetched from the Cilium repo and imported as ConfigMaps the Grafana sidecar loads.

### Gateway API on Kind

Ingress is feature-frozen upstream; this example uses **Gateway API**, Cilium's modern L7 stack.
Kind has no cloud LoadBalancer, so the Gateway runs in **host-network mode**
(`gatewayAPI.hostNetwork.enabled=true`): the `Gateway` listener on `:8080` binds the node's host
network and Kind maps host `:8080` → node `:8080`. HTTP-only demo. To use a different port, change the
`Gateway` listener port in `workload/gateway.yaml` and the `extraPortMappings` in `kind/cluster.yaml`.

### Getting HTTP (L7) metrics

Hubble only emits `hubble_http_*` series when Envoy parses the traffic. `workload/l7-policy.yaml`
attaches an L7 `CiliumNetworkPolicy` (allowing all methods) to podinfo, which turns on that L7
visibility. The traffic generator and `make traffic` then populate the HTTP dashboards.

### Identifying gateway/ingress traffic in the metrics

Traffic that enters through Cilium's L7 proxy (Ingress **or** Gateway API — they share one identity)
is tagged with the reserved identity **`reserved:ingress`**. `cilium/values-base.yaml` configures the
Hubble metric label contexts to make this visible two ways:

- **`flow` / `drop` / `tcp` / `icmp`** use `sourceContext`/`destinationContext` with a fallback chain
  `workload-name|reserved-identity`, so gateway traffic shows a literal label:

  ```
  hubble_tcp_flags_total{source="reserved:ingress",destination="podinfo",flag="FIN"} 3
  ```

- **`httpV2`** only honours `labelsContext` (discrete labels; it ignores `sourceContext` and has no
  reserved-identity field). There, gateway requests are the ones with **empty**
  `source_workload`/`source_pod`/`source_namespace` (the proxy has no workload), e.g.
  `sum(hubble_http_requests_total{source_workload=""})` isolates gateway-originated requests, while
  in-cluster callers report `source_workload="traffic-generator"`.

Available context values: `identity`, `namespace`, `pod`, `pod-name`, `dns`, `ip`,
`reserved-identity`, `workload`, `workload-name`, `app` (chain with `|`); and for `labelsContext`:
`source_*`/`destination_*` (`namespace`, `pod`, `workload`, `workload_kind`, `app`, `ip`) plus
`traffic_direction` (comma-separated).

#### Alternative: the legacy `http` metric for a literal `source="reserved:ingress"`

If you specifically want `reserved:ingress` as a label directly on the HTTP metric, the **v1 `http`**
metric uses `sourceContext`/`destinationContext` (which `httpV2` does not). Swap the `httpV2` line in
`cilium/values-base.yaml` for:

```yaml
      - http:sourceContext=workload-name|reserved-identity;destinationContext=workload-name|reserved-identity
```

giving `hubble_http_requests_total{source="reserved:ingress",destination="podinfo",reporter="client"}`.
Trade-offs (why this example defaults to `httpV2`): v1 `http` is **deprecated**, drops the `status`
label (response codes move to a separate `hubble_http_responses_total`), replaces the discrete
`source_workload`/`source_namespace` labels with a single combined `source`/`destination`, and leaves
the bundled "Hubble L7 HTTP Metrics by Workload" dashboard empty. The two can't run together — both
emit `hubble_http_requests_total`. (Remember to `rollout restart ds/cilium` after switching.)

> ⚠️ Changing `hubble.metrics` edits the Cilium **ConfigMap**, not the DaemonSet pod spec, so
> `helm upgrade` alone won't reload it. Restart the agents to apply:
> `kubectl -n kube-system rollout restart ds/cilium`. (A fresh `make up` picks it up automatically
> because the pods start with the config.)

## Layout

```
kind/cluster.yaml                        Kind config (no CNI, no kube-proxy, host :8080→node :8080)
cilium/values-base.yaml                  Cilium: kube-proxy replacement, hubble, gateway API
cilium/values-servicemonitor.yaml        overlay enabling ServiceMonitors after CRDs exist
monitoring/kube-prometheus-stack-*.yaml  Prometheus/Grafana values (selectors + dashboard sidecar)
dashboards/fetch-dashboards.sh           upstream Cilium/Hubble + local dashboards → ConfigMaps
dashboards/local/*.json                  custom dashboards (Cilium Gateway / Ingress Activity)
workload/                                podinfo, gateway + HTTPRoute, L7 policy, traffic generator
scripts/                                 up / traffic / dashboards / status helpers
Makefile                                 up · deploy · traffic · dashboards · status · down
```

## Troubleshooting

- `make status` — one-shot health check (pods, gateway reachability, sample Hubble metrics).
- Gateway returns `no healthy upstream`: podinfo not ready yet — `kubectl -n demo get pods`.
- Gateway address stays empty: check the GatewayClass is accepted — `kubectl get gatewayclass cilium`.
- Prometheus target missing: check `serviceMonitorSelectorNilUsesHelmValues: false` took effect and
  ServiceMonitors exist — `kubectl -n kube-system get servicemonitors`.
- New metric labels not showing after editing `hubble.metrics`: restart the agents —
  `kubectl -n kube-system rollout restart ds/cilium` (ConfigMap changes don't roll the DaemonSet).
- Grafana dashboard panels say "Datasource not found" or are empty: the upstream Cilium dashboard
  files are git symlinks (raw GitHub returns the link path, not JSON) and reference `${DS_PROMETHEUS}`.
  `fetch-dashboards.sh` fetches the real paths under `install/kubernetes/cilium/files/**/dashboards/`
  and substitutes the datasource uid — re-run it if you change the datasource.
- Bump versions if a chart is unavailable: `make up CILIUM_VERSION=1.17.5 KPS_VERSION=72.6.2`.
