#!/usr/bin/env bash
# ==============================================================================
# Portable Installer: GCP-Style Observability Stack on Kubernetes
# ==============================================================================
# Deploys:
#   - kube-prometheus-stack (Prometheus TSDB + Grafana + Alertmanager +
#     node-exporter + kube-state-metrics)
#   - OpenTelemetry Collector (OTLP receiver + Rook-Ceph scrape -> remote_write)
#   - Prometheus Blackbox Exporter (HTTP/HTTPS Uptime Checks)
#   - Custom Alert Policies (PrometheusRule)
#
# Automatically shares Ingress-NGINX VIP & inherits base domain (e.g. k8s.example.com).
#
# Usage:
#   ./install.sh
#   MONITORING_DOMAIN=k8s.example.com ./install.sh
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="${MONITORING_NAMESPACE:-monitoring}"
RELEASE_NAME="${RELEASE_NAME:-kps}"
MONITORING_DOMAIN="${MONITORING_DOMAIN:-}"

echo "🔍 Checking cluster connectivity..."
kubectl cluster-info >/dev/null

# Auto-install Helm into ~/.local/bin if missing
if ! command -v helm &>/dev/null; then
  export PATH="${HOME}/.local/bin:${PATH}"
  if ! command -v helm &>/dev/null; then
    echo "⬇️  Installing Helm CLI to ${HOME}/.local/bin..."
    mkdir -p "${HOME}/.local/bin"
    curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | HELM_INSTALL_DIR="${HOME}/.local/bin" USE_SUDO=false bash
  fi
fi

# Determine base domain (inherit from Ingress-NGINX if installed)
HAS_INGRESS=false
if kubectl -n ingress-nginx get svc ingress-nginx-controller &>/dev/null; then
  HAS_INGRESS=true
  if [[ -z "${MONITORING_DOMAIN}" ]]; then
    MONITORING_DOMAIN="$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.metadata.annotations.lab\.k8s/base-domain}' 2>/dev/null || true)"
    if [[ -z "${MONITORING_DOMAIN}" ]]; then
      FIRST_HOST="$(kubectl get ingress -n kubernetes-dashboard kubernetes-dashboard -o jsonpath='{.spec.rules[0].host}' 2>/dev/null || kubectl get ingress -n people-app people-web -o jsonpath='{.spec.rules[0].host}' 2>/dev/null || true)"
      if [[ "${FIRST_HOST}" == *.*.* ]]; then
        MONITORING_DOMAIN="${FIRST_HOST#*.}"
      fi
    fi
  fi
  if [[ -z "${MONITORING_DOMAIN}" ]]; then
    INGRESS_IP="$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    [[ -n "${INGRESS_IP}" ]] && MONITORING_DOMAIN="${INGRESS_IP}.sslip.io"
  fi
fi

echo "1/4 Resolving Helm chart (prometheus-community/kube-prometheus-stack)..."
CHART_REF="$(ls -t "${HOME}/.cache/helm/repository"/kube-prometheus-stack-*.tgz 2>/dev/null | head -n 1 || true)"
if [[ -z "${CHART_REF}" ]]; then
  helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
  helm repo update prometheus-community >/dev/null
  CHART_REF="prometheus-community/kube-prometheus-stack"
fi

HELM_EXTRA_ARGS=()
if [[ "${HAS_INGRESS}" == "true" && -n "${MONITORING_DOMAIN}" ]]; then
  echo "    Configuring Ingress routes under *.${MONITORING_DOMAIN}..."
  HELM_EXTRA_ARGS+=(
    --set "grafana.ingress.enabled=true"
    --set "grafana.ingress.ingressClassName=nginx"
    --set "grafana.ingress.hosts[0]=grafana.${MONITORING_DOMAIN}"
    --set "prometheus.ingress.enabled=true"
    --set "prometheus.ingress.ingressClassName=nginx"
    --set "prometheus.ingress.hosts[0]=prometheus.${MONITORING_DOMAIN}"
    --set "alertmanager.ingress.enabled=true"
    --set "alertmanager.ingress.ingressClassName=nginx"
    --set "alertmanager.ingress.hosts[0]=alerts.${MONITORING_DOMAIN}"
  )
fi

echo "2/4 Installing kube-prometheus-stack into namespace '${NAMESPACE}'..."
helm upgrade --install "${RELEASE_NAME}" "${CHART_REF}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  -f "${SCRIPT_DIR}/values-prometheus.yaml" \
  "${HELM_EXTRA_ARGS[@]}" \
  --wait \
  --timeout 8m

echo "3/4 Deploying OpenTelemetry Collector, Blackbox Uptime Probes & Alert Policies..."
kubectl apply -f "${SCRIPT_DIR}/otel-collector.yaml"
kubectl apply -f "${SCRIPT_DIR}/blackbox-uptime.yaml"
kubectl apply -f "${SCRIPT_DIR}/alerts-lab.yaml"

echo "4/4 Waiting for collectors & exporters..."
kubectl rollout status deployment/otel-collector -n "${NAMESPACE}" --timeout=180s
kubectl rollout status deployment/blackbox-exporter -n "${NAMESPACE}" --timeout=180s

GRAFANA_PASS="$(kubectl get secret "${RELEASE_NAME}-grafana" -n "${NAMESPACE}" -o jsonpath='{.data.admin-password}' | base64 -d)"

echo "=========================================================="
echo "✅ Monitoring Stack (Prometheus + Grafana + OTel + Blackbox) is Ready!"
if [[ "${HAS_INGRESS}" == "true" && -n "${MONITORING_DOMAIN}" ]]; then
  echo "   Grafana UI      : http://grafana.${MONITORING_DOMAIN}"
  echo "   Prometheus UI   : http://prometheus.${MONITORING_DOMAIN}"
  echo "   Alertmanager UI : http://alerts.${MONITORING_DOMAIN}"
else
  echo "   Port-forward Grafana: kubectl -n ${NAMESPACE} port-forward svc/${RELEASE_NAME}-grafana 3000:80"
fi
echo "   Grafana User    : admin"
echo "   Grafana Pass    : ${GRAFANA_PASS}"
echo "   OTLP gRPC/HTTP  : otel-collector.${NAMESPACE}.svc.cluster.local:4317 / :4318"
echo "=========================================================="
