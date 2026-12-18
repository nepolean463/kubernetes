#!/usr/bin/env bash
# ==============================================================================
# Clean Uninstaller: Remove Monitoring Stack, Collectors, PVCs & CRDs
# ==============================================================================
# Completely removes Prometheus, Grafana, Alertmanager, OTel Collector,
# Blackbox Exporter, Prometheus Operator CRDs, and persistent Ceph PVCs.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="${MONITORING_NAMESPACE:-monitoring}"
RELEASE_NAME="${RELEASE_NAME:-kps}"

echo "1/5 Removing Alert Policies, Blackbox Uptime Probes & OTel Collector..."
kubectl delete -f "${SCRIPT_DIR}/alerts-lab.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/blackbox-uptime.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/otel-collector.yaml" --ignore-not-found --wait=true

echo "2/5 Uninstalling Helm release '${RELEASE_NAME}'..."
if command -v helm &>/dev/null && helm status "${RELEASE_NAME}" -n "${NAMESPACE}" &>/dev/null; then
  helm uninstall "${RELEASE_NAME}" -n "${NAMESPACE}" --wait
fi

echo "3/5 Deleting persistent PVCs in '${NAMESPACE}'..."
if kubectl get ns "${NAMESPACE}" &>/dev/null; then
  kubectl delete pvc --all -n "${NAMESPACE}" --ignore-not-found --wait=true
fi

echo "4/5 Deleting Prometheus Operator CRDs..."
for crd in \
  alertmanagerconfigs.monitoring.coreos.com \
  alertmanagers.monitoring.coreos.com \
  podmonitors.monitoring.coreos.com \
  probes.monitoring.coreos.com \
  prometheusagents.monitoring.coreos.com \
  prometheuses.monitoring.coreos.com \
  prometheusrules.monitoring.coreos.com \
  scrapeconfigs.monitoring.coreos.com \
  servicemonitors.monitoring.coreos.com \
  thanosrulers.monitoring.coreos.com; do
  kubectl delete crd "${crd}" --ignore-not-found
done

echo "5/5 Deleting namespace '${NAMESPACE}'..."
if kubectl get ns "${NAMESPACE}" &>/dev/null; then
  kubectl delete namespace "${NAMESPACE}" --wait=true
fi

echo "✅ Monitoring stack and persistent volumes completely removed."
