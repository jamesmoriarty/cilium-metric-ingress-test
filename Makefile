# Cilium + Hubble metrics + Gateway API + Prometheus/Grafana — runnable local demo.
#
# Quickstart:  make up && make deploy && make dashboards
# Then open Grafana at http://localhost:3000 (admin/admin) and generate traffic with `make traffic`.

# Pinned versions (override on the command line, e.g. `make up CILIUM_VERSION=1.17.5`).
export CLUSTER_NAME    ?= cilium-demo
export CILIUM_VERSION  ?= 1.17.4
export KPS_VERSION     ?= 72.6.2

SHELL := /usr/bin/env bash

.DEFAULT_GOAL := help

.PHONY: help up deploy traffic dashboards status down clean

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

up: ## Create the cluster and install Cilium, Prometheus, Grafana, dashboards
	@./scripts/up.sh

deploy: ## Deploy the HTTP workload, gateway, L7 policy, and traffic generator
	@kubectl apply -f workload/
	@kubectl -n demo rollout status deploy/podinfo --timeout=3m
	@echo "Deployed. Try: curl http://localhost:8080/  (or 'make traffic')"

traffic: ## Send HTTP traffic through the gateway from the host (Ctrl-C to stop)
	@./scripts/traffic.sh

dashboards: ## Port-forward Grafana (3000), Prometheus (9090), Hubble UI (12000)
	@./scripts/dashboards.sh

status: ## Show health of the stack end to end
	@./scripts/status.sh

down: ## Delete the Kind cluster
	@kind delete cluster --name $(CLUSTER_NAME)

clean: down ## Alias for down
