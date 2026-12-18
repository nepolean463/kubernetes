# GCP-Style Kubernetes Monitoring & Observability Stack

Implements a full **Metric Collection → Metric Storage → Visualization, Uptime Checks & Alerting** observability pipeline mirroring Google Cloud Monitoring on Kubernetes.

## Architecture Mapping

| GCP Monitoring Layer | Component in This Stack | Role |
| :--- | :--- | :--- |
| **Ops Agent (Host Metrics)** | `prometheus-node-exporter` (DaemonSet) | CPU, memory, disk I/O, and network telemetry from every cluster VM |
| **GKE Automatic Ingestion** | `kube-state-metrics` + Kubelet/cAdvisor | Pod states, deployment replicas, PVC usage, container metrics |
| **Prometheus + OpenTelemetry** | `otel-collector` (`4317` gRPC / `4318` HTTP) | Receives app OTLP telemetry & scrapes Rook-Ceph (`:9283`, `:9926`), exporting via `remote_write` |
| **Cloud Monitoring Storage & API** | Prometheus Server (`1Gi` PVC, `2d` retention) | Persistent TSDB on default StorageClass (`rook-ceph-block`) + PromQL API |
| **Dashboards** | **Grafana** (`512Mi` PVC) | Built-in K8s/Node dashboards + importable Ceph & Blackbox dashboards |
| **Uptime Checks** | **Blackbox Exporter** (`Probe` CRDs) | Probes `people-app`, `ingress-nginx`, and `kubernetes-dashboard` |
| **Alert Policies & Notifications** | **Alertmanager** + `PrometheusRule` | Alerts on uptime failure, Ceph health degradation, and OSD down |

---

## Quick Start

### Install
```bash
./manifests/monitoring/install.sh
```
- Automatically inherits the base domain from `ingress-nginx` (e.g. `k8s.example.com`), creating:
  - `http://grafana.k8s.example.com`
  - `http://prometheus.k8s.example.com`
  - `http://alerts.k8s.example.com`
- Override the domain anytime with `MONITORING_DOMAIN=apps.mydomain.com ./manifests/monitoring/install.sh`.

### Grafana Credentials
- **Username:** `admin`
- **Default Password:** `admin-lab-password` *(configured in [values-prometheus.yaml](./values-prometheus.yaml) — change `grafana.adminPassword` before installing for shared environments)*
- **Retrieve from cluster Secret anytime:**
  ```bash
  kubectl get secret kps-grafana -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d; echo
  ```

### Recommended Grafana Dashboards to Import
1. **Rook-Ceph Cluster:** Grafana ID `2842` (or `5336` for OSDs, `5342` for Pools)
2. **Blackbox Exporter (Uptime Checks):** Grafana ID `7587`
3. **Kubernetes Cluster / Nodes:** Pre-installed automatically by `kube-prometheus-stack`

### Send Custom OTLP Metrics from Apps
Any workload inside the cluster can push OpenTelemetry metrics directly to:
- **OTLP gRPC:** `otel-collector.monitoring.svc.cluster.local:4317`
- **OTLP HTTP:** `otel-collector.monitoring.svc.cluster.local:4318`

---

## Clean Uninstall (Deletes Persistence Too)

Removes the Helm release, OpenTelemetry Collector, Blackbox Exporter, Alert Rules, **all Ceph PVCs**, Prometheus Operator CRDs, and the `monitoring` namespace:

```bash
./manifests/monitoring/uninstall.sh
```
