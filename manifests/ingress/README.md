# Single-VIP Ingress Reverse Proxy (`ingress-nginx`)

Industry-standard single LoadBalancer VIP architecture for all HTTP/HTTPS applications on Kubernetes.

Instead of allocating a separate MetalLB IP for every web application, **one** `LoadBalancer` VIP serves `ingress-nginx-controller`, and all web apps use `ClusterIP` services routed by hostname (`*.k8s.example.com`).

## Architecture

```text
All HTTP/HTTPS Apps (*.k8s.example.com)
  ├── https://dashboard.k8s.example.com
  ├── http://people.k8s.example.com
  └── http://<app>-<ns>.k8s.example.com  (optional Knative serverless apps)
                         │
                         ▼ (ONE wildcard DNS rule: address=/k8s.example.com/<SINGLE_VIP>)
         MetalLB Single VIP (ingress-nginx-controller)
                         │
        ┌────────────────┼────────────────┐
        ▼                ▼                ▼
   Dashboard          People App       Kourier (ClusterIP)
  (ClusterIP)        (ClusterIP)      -> Knative Pods
```

## Quick Start

```bash
# Install Ingress-NGINX, migrate Dashboard/People-app to ClusterIP, and create Ingress rules
./manifests/ingress/install.sh

# Or pin a specific MetalLB VIP and custom base domain:
INGRESS_LB_IP=<YOUR_VIP> INGRESS_DOMAIN=k8s.example.com ./manifests/ingress/install.sh
```

## DNS Configuration (Wildcard — Done Once)

Point your wildcard domain to the single `ingress-nginx-controller` `EXTERNAL-IP`:

```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller
```

In `dnsmasq` (or Pi-hole / router DNS):
```ini
address=/k8s.example.com/<INGRESS_EXTERNAL_IP>
```

## Integrating Knative (Zero Extra MetalLB IPs)

When `ingress-nginx` is present, [manifests/knative/install.sh](../knative/install.sh) automatically runs Kourier in `ClusterIP` mode and creates a wildcard `Ingress` (`*.k8s.example.com` → `kourier-internal:80`) sharing the exact same VIP:

```bash
CUSTOM_DOMAIN=k8s.example.com ./manifests/knative/install.sh --openshift-urls --with-registry
```

When Knative is uninstalled (`./manifests/knative/uninstall.sh`), the wildcard `Ingress` is removed while `ingress-nginx` and your core apps remain active.
