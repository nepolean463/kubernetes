#!/usr/bin/env bash
# ==============================================================================
# Clean Uninstaller: Remove Ingress-NGINX and Route Definitions
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

kubectl delete -f "${SCRIPT_DIR}/routes/people-ingress.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/routes/dashboard-ingress.yaml" --ignore-not-found --wait=true
kubectl delete -f "${SCRIPT_DIR}/ingress-nginx.yaml" --ignore-not-found --wait=true

if kubectl get ns ingress-nginx &>/dev/null; then
  kubectl wait --for=delete namespace/ingress-nginx --timeout=120s || true
fi

echo "✅ Ingress-NGINX removed cleanly."
