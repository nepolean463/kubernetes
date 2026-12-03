#!/usr/bin/env bash
# ==============================================================================
# Clean Uninstaller: Remove Knative Serving, Kourier & Sample Apps
# ==============================================================================
# Leaves the rest of the Kubernetes cluster completely clean.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "1/4 Removing sample Cloud Run service (if present)..."
kubectl delete -f "${SCRIPT_DIR}/sample-hello.yaml" --ignore-not-found --wait=true

echo "2/4 Removing Kourier Ingress Gateway..."
kubectl delete -f "${SCRIPT_DIR}/kourier.yaml" --ignore-not-found --wait=true

echo "3/4 Removing Knative Serving Core & CRDs..."
kubectl delete -f "${SCRIPT_DIR}/serving-core.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/serving-crds.yaml" --ignore-not-found --wait=true

echo "4/4 Waiting for namespaces to finish terminating..."
for ns in kourier-system knative-serving; do
  if kubectl get ns "${ns}" &>/dev/null; then
    kubectl wait --for=delete "namespace/${ns}" --timeout=120s || true
  fi
done

echo "✅ Cluster is clean of Knative Serving, Kourier, and sample serverless apps."
