#!/usr/bin/env bash
# ==============================================================================
# DIY Kubernetes User Provisioner (X.509 Client Certificate via K8s CSR API)
# ==============================================================================
# Creates a real Kubernetes User using native CertificateSigningRequest + RBAC
# (no SSH to control plane or direct access to ca.key required) and writes a
# standalone <username>.kubeconfig under manifests/rbac/certs/.
#
# Usage:
#   ./create-user.sh <username> [group] [namespace] [clusterrole] [days]
#
# Examples:
#   ./create-user.sh alice developers default ns-developer
#   ./create-user.sh bob auditors default ns-readonly 30
#   ./create-user.sh viewer ops "" cluster-viewer
# ==============================================================================
set -euo pipefail

if [[ $# -lt 1 || "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  sed -n '2,16p' "$0"
  exit 0
fi

USERNAME="$1"
GROUP="${2:-developers}"
NAMESPACE="${3:-default}"
ROLE_NAME="${4:-ns-developer}"
DAYS="${5:-365}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/certs/${USERNAME}"
CSR_NAME="user-${USERNAME}"
EXPIRATION_SECONDS=$((DAYS * 86400))

for cmd in kubectl openssl base64; do
  if ! command -v "${cmd}" &>/dev/null; then
    echo "❌ Error: '${cmd}' is required." >&2
    exit 1
  fi
done

echo "🔍 Checking cluster access & ensuring base RBAC roles exist..."
kubectl cluster-info >/dev/null
kubectl apply -f "${SCRIPT_DIR}/roles.yaml" >/dev/null

mkdir -p "${OUT_DIR}"
chmod 700 "${OUT_DIR}"

echo "1/5 Generating private key and CSR for user '${USERNAME}' (group: '${GROUP}')..."
openssl genrsa -out "${OUT_DIR}/${USERNAME}.key" 2048 2>/dev/null
chmod 600 "${OUT_DIR}/${USERNAME}.key"

openssl req -new \
  -key "${OUT_DIR}/${USERNAME}.key" \
  -out "${OUT_DIR}/${USERNAME}.csr" \
  -subj "/CN=${USERNAME}/O=${GROUP}"

CSR_B64="$(base64 < "${OUT_DIR}/${USERNAME}.csr" | tr -d '\r\n')"

echo "2/5 Submitting Kubernetes CertificateSigningRequest (${CSR_NAME})..."
kubectl delete csr "${CSR_NAME}" --ignore-not-found >/dev/null
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${CSR_NAME}
spec:
  request: ${CSR_B64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: ${EXPIRATION_SECONDS}
  usages:
    - client auth
EOF

echo "3/5 Approving CSR and retrieving signed client certificate..."
kubectl certificate approve "${CSR_NAME}"

CERT_B64=""
for _ in $(seq 1 20); do
  CERT_B64="$(kubectl get csr "${CSR_NAME}" -o jsonpath='{.status.certificate}' 2>/dev/null || true)"
  if [[ -n "${CERT_B64}" ]]; then
    break
  fi
  sleep 1
done

if [[ -z "${CERT_B64}" ]]; then
  echo "❌ Timed out waiting for signed certificate from kube-controller-manager." >&2
  exit 1
fi

echo "${CERT_B64}" | base64 -d > "${OUT_DIR}/${USERNAME}.crt"

echo "4/5 Binding RBAC role '${ROLE_NAME}' to user '${USERNAME}'..."
if [[ -n "${NAMESPACE}" ]]; then
  kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1 || kubectl create namespace "${NAMESPACE}" >/dev/null
  cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${USERNAME}-${ROLE_NAME}
  namespace: ${NAMESPACE}
subjects:
  - kind: User
    name: ${USERNAME}
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: ${ROLE_NAME}
  apiGroup: rbac.authorization.k8s.io
EOF
else
  cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: ${USERNAME}-${ROLE_NAME}
subjects:
  - kind: User
    name: ${USERNAME}
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: ${ROLE_NAME}
  apiGroup: rbac.authorization.k8s.io
EOF
fi

echo "5/5 Building standalone kubeconfig..."
CLUSTER_NAME="$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')"
SERVER_URL="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')"
CA_DATA="$(kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')"

USER_KUBECONFIG="${OUT_DIR}/${USERNAME}.kubeconfig"
if [[ -n "${CA_DATA}" ]]; then
  echo "${CA_DATA}" | base64 -d > "${OUT_DIR}/ca.crt"
  kubectl config set-cluster "${CLUSTER_NAME}" \
    --server="${SERVER_URL}" \
    --certificate-authority="${OUT_DIR}/ca.crt" \
    --embed-certs=true \
    --kubeconfig="${USER_KUBECONFIG}" >/dev/null
else
  kubectl config set-cluster "${CLUSTER_NAME}" \
    --server="${SERVER_URL}" \
    --kubeconfig="${USER_KUBECONFIG}" >/dev/null
fi

kubectl config set-credentials "${USERNAME}" \
  --client-certificate="${OUT_DIR}/${USERNAME}.crt" \
  --client-key="${OUT_DIR}/${USERNAME}.key" \
  --embed-certs=true \
  --kubeconfig="${USER_KUBECONFIG}" >/dev/null

CONTEXT_NS="${NAMESPACE:-default}"
kubectl config set-context "${USERNAME}@${CLUSTER_NAME}" \
  --cluster="${CLUSTER_NAME}" \
  --user="${USERNAME}" \
  --namespace="${CONTEXT_NS}" \
  --kubeconfig="${USER_KUBECONFIG}" >/dev/null

kubectl config use-context "${USERNAME}@${CLUSTER_NAME}" \
  --kubeconfig="${USER_KUBECONFIG}" >/dev/null

chmod 600 "${USER_KUBECONFIG}"

echo "=========================================================="
echo "✅ Kubernetes User '${USERNAME}' created!"
echo "   Group       : ${GROUP}"
echo "   Scope       : ${NAMESPACE:-<cluster-wide>}"
echo "   RBAC Role   : ${ROLE_NAME}"
echo "   Kubeconfig  : ${USER_KUBECONFIG}"
echo ""
echo "🧪 Test permissions:"
echo "   export KUBECONFIG=${USER_KUBECONFIG}"
echo "   kubectl auth can-i --list"
echo "   kubectl get pods"
echo "=========================================================="
