#!/usr/bin/env bash
# ==============================================================================
# Portable Installer: Single-VIP Ingress-NGINX Reverse Proxy
# ==============================================================================
# Deploys Ingress-NGINX (controller v1.15.1) behind ONE LoadBalancer VIP for
# all HTTP/HTTPS apps on the cluster.
#
# Usage:
#   ./install.sh                              # Auto-assign LB IP, domain k8s.example.com
#   INGRESS_LB_IP=<VIP> ./install.sh          # Pin specific MetalLB VIP
#   INGRESS_DOMAIN=apps.mydomain.com ./install.sh
#   MIGRATE_APPS=true ./install.sh            # Convert dashboard/people-app LB -> ClusterIP + Ingress
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INGRESS_LB_IP="${INGRESS_LB_IP:-}"
INGRESS_DOMAIN="${INGRESS_DOMAIN:-k8s.example.com}"
MIGRATE_APPS="${MIGRATE_APPS:-true}"

for arg in "$@"; do
  case "${arg}" in
    --no-migrate) MIGRATE_APPS=false ;;
    --help|-h)
      sed -n '2,15p' "$0"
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

if [[ "${MIGRATE_APPS}" == "true" ]]; then
  echo "1/4 Converting existing HTTP/HTTPS LoadBalancer services to ClusterIP (if present)..."
  if kubectl -n kubernetes-dashboard get svc kubernetes-dashboard &>/dev/null; then
    kubectl -n kubernetes-dashboard patch svc kubernetes-dashboard -p '{"spec":{"type":"ClusterIP"}}' || true
  fi
  if kubectl -n people-app get svc people-web-service &>/dev/null; then
    kubectl -n people-app patch svc people-web-service -p '{"spec":{"type":"ClusterIP"}}' || true
  fi
fi

echo "2/4 Installing Ingress-NGINX Controller..."
kubectl apply -f "${SCRIPT_DIR}/ingress-nginx.yaml"

if [[ -n "${INGRESS_LB_IP}" ]]; then
  echo "    Pinning MetalLB VIP: ${INGRESS_LB_IP}"
  kubectl annotate svc ingress-nginx-controller -n ingress-nginx \
    "metallb.universe.tf/loadBalancerIPs=${INGRESS_LB_IP}" --overwrite
fi

kubectl annotate svc ingress-nginx-controller -n ingress-nginx \
  "lab.k8s/base-domain=${INGRESS_DOMAIN}" --overwrite

echo "3/4 Waiting for Ingress-NGINX Controller & admission webhook..."
kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s

VIP=""
for _ in $(seq 1 30); do
  VIP="$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
  if [[ -z "${VIP}" ]]; then
    VIP="$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  fi
  if [[ -n "${VIP}" ]]; then
    break
  fi
  sleep 2
done

echo "4/4 Creating Ingress routes for installed cluster apps (*.${INGRESS_DOMAIN})..."
if kubectl -n kubernetes-dashboard get svc kubernetes-dashboard &>/dev/null; then
  sed "s/k8s\.example\.com/${INGRESS_DOMAIN}/g" "${SCRIPT_DIR}/routes/dashboard-ingress.yaml" | kubectl apply -f -
fi
if kubectl -n people-app get svc people-web-service &>/dev/null; then
  sed "s/k8s\.example\.com/${INGRESS_DOMAIN}/g" "${SCRIPT_DIR}/routes/people-ingress.yaml" | kubectl apply -f -
fi

echo "=========================================================="
echo "✅ Single-VIP Ingress-NGINX Reverse Proxy is ready!"
echo "   Single VIP      : ${VIP:-<pending>}"
echo "   Base Domain     : ${INGRESS_DOMAIN}"
if kubectl -n kubernetes-dashboard get ingress kubernetes-dashboard &>/dev/null; then
  echo "   Dashboard URL   : https://dashboard.${INGRESS_DOMAIN}"
fi
if kubectl -n people-app get ingress people-web &>/dev/null; then
  echo "   People App URL  : http://people.${INGRESS_DOMAIN}"
fi
echo ""
echo "📌 Add ONE wildcard DNS rule in your DNS server (e.g. dnsmasq):"
echo "   address=/${INGRESS_DOMAIN}/${VIP:-<INGRESS_VIP>}"
echo "=========================================================="
