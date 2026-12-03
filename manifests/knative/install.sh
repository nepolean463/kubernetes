#!/usr/bin/env bash
# ==============================================================================
# Portable Installer: Knative Serving + Kourier + Optional Local Registry
# ==============================================================================
# Works on ANY Kubernetes cluster with a LoadBalancer provider (MetalLB, EKS,
# GKE, AKS, k3s/ServiceLB, etc.).
#
# Usage:
#   ./install.sh                              # Knative + Kourier only (auto LB IP)
#   ./install.sh --with-sample                # Also deploy sample-hello.yaml
#   ./install.sh --with-registry              # Also deploy local Artifact Registry
#   ./install.sh --short-urls                 # Use clean <app>.<domain> URLs
#   ./install.sh --openshift-urls             # Use <app>-<namespace>.<domain> URLs
#   CUSTOM_DOMAIN=k8s.example.com ./install.sh --short-urls --with-registry
#   KOURIER_LB_IP=<LB_IP> ./install.sh --with-registry
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KOURIER_LB_IP="${KOURIER_LB_IP:-}"
CUSTOM_DOMAIN="${CUSTOM_DOMAIN:-}"
DOMAIN_TEMPLATE="${DOMAIN_TEMPLATE:-}"
BEHIND_INGRESS="${BEHIND_INGRESS:-auto}"
SHORT_URLS="${SHORT_URLS:-false}"
OPENSHIFT_URLS="${OPENSHIFT_URLS:-false}"
WITH_SAMPLE="${WITH_SAMPLE:-false}"
WITH_REGISTRY="${WITH_REGISTRY:-false}"

for arg in "$@"; do
  case "${arg}" in
    --with-sample) WITH_SAMPLE=true ;;
    --with-registry) WITH_REGISTRY=true ;;
    --short-urls) SHORT_URLS=true ;;
    --openshift-urls) OPENSHIFT_URLS=true ;;
    --behind-ingress) BEHIND_INGRESS=true ;;
    --standalone) BEHIND_INGRESS=false ;;
    --help|-h)
      sed -n '2,18p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      exit 1
      ;;
  esac
done

echo "🔍 Checking cluster connectivity..."
kubectl cluster-info >/dev/null

USE_INGRESS=false
if [[ -z "${KOURIER_LB_IP}" ]]; then
  if [[ "${BEHIND_INGRESS}" == "true" ]]; then
    USE_INGRESS=true
  elif [[ "${BEHIND_INGRESS}" == "auto" ]] && kubectl -n ingress-nginx get svc ingress-nginx-controller &>/dev/null; then
    USE_INGRESS=true
  fi
fi

if [[ -z "${DOMAIN_TEMPLATE}" ]]; then
  if [[ "${OPENSHIFT_URLS}" == "true" ]]; then
    DOMAIN_TEMPLATE="{{.Name}}-{{.Namespace}}.{{.Domain}}"
  elif [[ "${USE_INGRESS}" == "true" || "${SHORT_URLS}" == "true" ]]; then
    # Clean single-level URL (<app>.<domain>) matching *.domain wildcard DNS & Ingress
    DOMAIN_TEMPLATE="{{.Name}}.{{.Domain}}"
  fi
fi

echo "1/5 Installing Knative Serving CRDs..."
kubectl apply -f "${SCRIPT_DIR}/serving-crds.yaml"
kubectl wait --for=condition=Established --all crd --timeout=90s

echo "2/5 Installing Knative Serving Core..."
# First apply creates the webhook Deployment; re-apply once webhook is Ready
kubectl apply -f "${SCRIPT_DIR}/serving-core.yaml" || true
kubectl wait --for=condition=Available deployment/webhook -n knative-serving --timeout=180s
kubectl apply -f "${SCRIPT_DIR}/serving-core.yaml"

echo "3/5 Installing Kourier Ingress Gateway..."
kubectl apply -f "${SCRIPT_DIR}/kourier.yaml"

if [[ "${USE_INGRESS}" == "true" ]]; then
  echo "    Sharing single Ingress-NGINX VIP (converting Kourier Service to ClusterIP)..."
  kubectl patch svc kourier -n kourier-system -p '{"spec":{"type":"ClusterIP"}}'
elif [[ -n "${KOURIER_LB_IP}" ]]; then
  echo "    Pinning Kourier MetalLB LoadBalancer IP: ${KOURIER_LB_IP}"
  kubectl annotate svc kourier -n kourier-system \
    "metallb.universe.tf/loadBalancerIPs=${KOURIER_LB_IP}" --overwrite
fi

echo "4/5 Waiting for Knative & Kourier deployments..."
kubectl wait --for=condition=Available deployment --all -n knative-serving --timeout=180s
kubectl wait --for=condition=Available deployment --all -n kourier-system --timeout=180s

echo "5/5 Configuring ingress class and external domain..."
kubectl patch configmap/config-network -n knative-serving \
  --type merge \
  -p '{"data":{"ingress-class":"kourier.ingress.networking.knative.dev"}}'

EXTERNAL_IP=""
EXTERNAL_HOST=""
LB_NS="kourier-system"
LB_SVC="kourier"
if [[ "${USE_INGRESS}" == "true" ]]; then
  LB_NS="ingress-nginx"
  LB_SVC="ingress-nginx-controller"
fi

for _ in $(seq 1 30); do
  EXTERNAL_IP="$(kubectl get svc "${LB_SVC}" -n "${LB_NS}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
  EXTERNAL_HOST="$(kubectl get svc "${LB_SVC}" -n "${LB_NS}" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  if [[ -n "${EXTERNAL_IP}" || -n "${EXTERNAL_HOST}" ]]; then
    break
  fi
  sleep 2
done

INHERITED_DOMAIN=""
if [[ -z "${CUSTOM_DOMAIN}" && "${USE_INGRESS}" == "true" ]]; then
  INHERITED_DOMAIN="$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.metadata.annotations.lab\.k8s/base-domain}' 2>/dev/null || true)"
  if [[ -z "${INHERITED_DOMAIN}" ]]; then
    # Fallback: derive base domain from existing dashboard or people-web Ingress host (e.g. dashboard.k8s.example.com -> k8s.example.com)
    FIRST_HOST="$(kubectl get ingress -n kubernetes-dashboard kubernetes-dashboard -o jsonpath='{.spec.rules[0].host}' 2>/dev/null || kubectl get ingress -n people-app people-web -o jsonpath='{.spec.rules[0].host}' 2>/dev/null || true)"
    if [[ "${FIRST_HOST}" == *.*.* ]]; then
      INHERITED_DOMAIN="${FIRST_HOST#*.}"
    fi
  fi
fi

if [[ -n "${CUSTOM_DOMAIN}" ]]; then
  DOMAIN="${CUSTOM_DOMAIN}"
elif [[ -n "${INHERITED_DOMAIN}" ]]; then
  echo "    Auto-detected base domain from Ingress-NGINX: ${INHERITED_DOMAIN}"
  DOMAIN="${INHERITED_DOMAIN}"
elif [[ -n "${EXTERNAL_IP}" ]]; then
  DOMAIN="${EXTERNAL_IP}.sslip.io"
elif [[ -n "${EXTERNAL_HOST}" ]]; then
  DOMAIN="${EXTERNAL_HOST}"
else
  echo "⚠️  Warning: ${LB_NS}/${LB_SVC} did not receive an EXTERNAL-IP within 60s."
  exit 1
fi

kubectl patch configmap/config-domain -n knative-serving \
  --type merge \
  -p "{\"data\":{\"${DOMAIN}\":\"\"}}"

if [[ -n "${DOMAIN_TEMPLATE}" ]]; then
  echo "    Setting URL template: ${DOMAIN_TEMPLATE}"
  kubectl patch configmap/config-network -n knative-serving \
    --type merge \
    -p "{\"data\":{\"domain-template\":\"${DOMAIN_TEMPLATE}\"}}"
fi

if [[ "${USE_INGRESS}" == "true" ]]; then
  echo "    Creating wildcard Ingress (*.${DOMAIN} -> kourier-internal:80)..."
  cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: knative-wildcard
  namespace: kourier-system
  annotations:
    nginx.ingress.kubernetes.io/proxy-read-timeout: "300"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "300"
spec:
  ingressClassName: nginx
  rules:
    - host: "*.${DOMAIN}"
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: kourier-internal
                port:
                  number: 80
EOF
fi

if [[ "${WITH_REGISTRY}" == "true" ]]; then
  echo "📦 Deploying local Artifact Registry (namespace: artifact-registry)..."
  kubectl apply -f "${SCRIPT_DIR}/registry.yaml"
  kubectl rollout status deployment/artifact-registry -n artifact-registry --timeout=120s
  kubectl rollout status daemonset/registry-node-trust -n artifact-registry --timeout=120s

  echo "    Allowing localhost:5000 in Knative tag-resolution skip list..."
  kubectl patch configmap/config-deployment -n knative-serving \
    --type merge \
    -p '{"data":{"registries-skipping-tag-resolving":"kind.local,ko.local,dev.local,localhost:5000"}}'
fi

echo "=========================================================="
echo "✅ Knative Serving + Kourier is ready!"
echo "   Gateway Endpoint : ${EXTERNAL_IP:-${EXTERNAL_HOST}} ($([[ "${USE_INGRESS}" == "true" ]] && echo 'Shared Ingress-NGINX VIP' || echo 'Kourier LB'))"
echo "   Base Domain      : ${DOMAIN}"
if [[ "${WITH_REGISTRY}" == "true" ]]; then
  echo "   Local Registry   : localhost:5000 (via port-forward/NodePort 30500)"
fi
echo "=========================================================="

if [[ "${WITH_SAMPLE}" == "true" ]]; then
  echo "🚀 Deploying sample Cloud Run service (hello-cloudrun)..."
  kubectl apply -f "${SCRIPT_DIR}/sample-hello.yaml"
  kubectl wait ksvc/hello-cloudrun --for=condition=Ready --timeout=120s
  APP_URL="$(kubectl get ksvc hello-cloudrun -o jsonpath='{.status.url}')"
  echo "✅ Sample service Ready: ${APP_URL}"
fi
