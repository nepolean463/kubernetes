#!/usr/bin/env bash
# ==============================================================================
# Clean Remover: Delete a DIY Kubernetes User, Bindings, CSR & Local Certs
# ==============================================================================
# Usage:
#   ./delete-user.sh <username> [namespace] [clusterrole]
# ==============================================================================
set -euo pipefail

if [[ $# -lt 1 || "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  sed -n '2,7p' "$0"
  exit 0
fi

USERNAME="$1"
NAMESPACE="${2:-default}"
ROLE_NAME="${3:-ns-developer}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/certs/${USERNAME}"

echo "🧹 Removing RBAC bindings, CSR, and local credentials for '${USERNAME}'..."
kubectl delete rolebinding "${USERNAME}-${ROLE_NAME}" -n "${NAMESPACE}" --ignore-not-found
kubectl delete clusterrolebinding "${USERNAME}-${ROLE_NAME}" --ignore-not-found
kubectl delete csr "user-${USERNAME}" --ignore-not-found
rm -rf "${OUT_DIR}"

echo "✅ User '${USERNAME}' cleaned up."
