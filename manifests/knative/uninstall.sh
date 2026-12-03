#!/usr/bin/env bash
# ==============================================================================
# Clean Uninstaller: Remove Knative Serving, Kourier, Registry & Lab Apps
# ==============================================================================
# Leaves the Kubernetes cluster and node containerd configs completely clean.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "1/5 Removing lab & sample Cloud Run services (if present)..."
kubectl delete -f "${SCRIPT_DIR}/lab-helloworld/service.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/sample-hello.yaml" --ignore-not-found --wait=true

echo "2/5 Removing local Artifact Registry & node trust DaemonSet (if present)..."
if kubectl get ns artifact-registry &>/dev/null; then
  # Delete DaemonSet first and wait so preStop/SIGTERM removes /etc/containerd/certs.d/localhost:5000
  kubectl delete daemonset/registry-node-trust -n artifact-registry --ignore-not-found --wait=true
  kubectl delete -f "${SCRIPT_DIR}/registry.yaml" --ignore-not-found --wait=true
fi

echo "3/5 Removing Kourier Ingress Gateway..."
kubectl delete -f "${SCRIPT_DIR}/kourier.yaml" --ignore-not-found --wait=true

echo "4/5 Removing Knative Serving Core & CRDs..."
kubectl delete -f "${SCRIPT_DIR}/serving-core.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/serving-crds.yaml" --ignore-not-found --wait=true

echo "5/5 Waiting for namespaces to finish terminating..."
for ns in artifact-registry kourier-system knative-serving; do
  if kubectl get ns "${ns}" &>/dev/null; then
    kubectl wait --for=delete "namespace/${ns}" --timeout=120s || true
  fi
done

echo "✅ Cluster is completely clean (Knative, Kourier, local registry, and lab apps removed)."
