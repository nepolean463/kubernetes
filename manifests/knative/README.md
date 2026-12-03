# Knative Serving + Kourier (Cloud Run-like Serverless on Kubernetes)

A self-contained, portable setup to deploy a **Google Cloud Run-equivalent** serverless platform on **any Kubernetes cluster** using **Knative Serving (`v1.24.1`)** and **Kourier (`v1.24.2`)**.

## Features
- **Scale-to-Zero & Cold-Start Wakeup:** Pods automatically terminate when idle and wake up on incoming HTTP traffic via the Knative Activator.
- **Automatic URLs (`sslip.io`):** Every deployed `Service` (`ksvc`) automatically receives a working DNS endpoint (`http://<app>.<namespace>.<lb-ip>.sslip.io`) with zero router/DNS configuration.
- **Immutable Revisions & Traffic Splitting:** Canary and Blue-Green deployments out of the box.
- **1-Command Install & Clean Teardown:** Spin up on demand for testing, then wipe cleanly back to a bare cluster before shutdown.

---

## Directory Contents

| File | Purpose |
| :--- | :--- |
| [serving-crds.yaml](./serving-crds.yaml) | Knative Serving Custom Resource Definitions (`v1.24.1`) |
| [serving-core.yaml](./serving-core.yaml) | Knative Serving core (`controller`, `autoscaler`, `activator`, `webhook`) |
| [kourier.yaml](./kourier.yaml) | Lightweight Envoy-based Knative Ingress (`v1.24.2`) |
| [install.sh](./install.sh) | Portable installer (auto-detects LB IP, or accepts `KOURIER_LB_IP`, `--with-registry`, `--with-sample`) |
| [uninstall.sh](./uninstall.sh) | Clean uninstaller removing lab apps, local registry + node configs, Kourier, Knative core, CRDs |
| [registry.yaml](./registry.yaml) | Self-hosted `registry:2.8.3` + temporary node `containerd` `certs.d` sync DaemonSet |
| [sample-hello.yaml](./sample-hello.yaml) | Sample scale-to-zero Cloud Run-style service (`hello-cloudrun`) |
| [lab-helloworld/](./lab-helloworld/) | Modern Node.js 22 + Express 5 Cloud Run lab app (`Dockerfile`, `service.yaml`) |
| [CLOUD_RUN_LAB.md](./CLOUD_RUN_LAB.md) | Step-by-step Tasks 1–6 hands-on guide mirroring the Google Cloud Run + Artifact Registry lab |

---

## Prerequisites

1. A working Kubernetes cluster with `kubectl` configured locally (or via `export KUBECONFIG=/path/to/kubeconfig`).
2. A **LoadBalancer provider** (e.g., **MetalLB** on bare-metal/homelab, ServiceLB on k3s, or a cloud LB on GKE/EKS/AKS).
3. **Outbound internet / registry access from pods** (Knative's `controller` resolves public container image tags to SHA digests over HTTPS).

> [!NOTE]
> **Homelab / Dual-NIC Networking Note (IPv6 & MTU):**
> If a `Revision` fails with `failed to resolve image to digest: context deadline exceeded`:
> 1. Ensure nodes disable IPv6 on physical/external NICs while **keeping `::1` enabled on loopback `lo`** (required by `kube-apiserver`):
>    ```ini
>    net.ipv6.conf.all.disable_ipv6 = 1
>    net.ipv6.conf.default.disable_ipv6 = 1
>    net.ipv6.conf.lo.disable_ipv6 = 0
>    ```
> 2. Ensure external/CNI MTUs match (e.g., node NIC `1500`, `flannel.1` / `cni0` / `veth*` `1450`). An MTU mismatch breaks TLS handshakes inside pods even when `ping` works.

---

## Quick Start

### Standard Installation (Recommended — Uses Your Current `kubectl` Context)

```bash
# Install Knative + Kourier + auto-detect LoadBalancer IP + deploy sample app
./manifests/knative/install.sh --with-sample

# Or optionally pin specific MetalLB IPs from your pool:
KOURIER_LB_IP=<YOUR_KOURIER_IP> ./manifests/knative/install.sh --with-sample
```

<details>
<summary>Alternative: If kubectl is only configured on a remote control-plane host</summary>

```bash
scp -r manifests/knative <USER>@<CONTROL_PLANE_IP>:~/manifests/
ssh <USER>@<CONTROL_PLANE_IP> "~/manifests/knative/install.sh --with-sample"
```

</details>

### Optional Environment Variables (`install.sh`)

| Variable | Default | Description |
| :--- | :--- | :--- |
| `KOURIER_LB_IP` | *(empty — auto-assigned)* | Optional MetalLB IP to pin via `metallb.universe.tf/loadBalancerIPs` (forces standalone LB mode) |
| `BEHIND_INGRESS` | `auto` | `auto` shares `ingress-nginx-controller` VIP when installed (0 extra MetalLB IPs); `--standalone` forces a dedicated Kourier LB |
| `CUSTOM_DOMAIN` | `<EXTERNAL-IP>.sslip.io` | Override the base domain in `config-domain` (e.g., `k8s.example.com`) |
| `DOMAIN_TEMPLATE` | `{{.Name}}.{{.Domain}}` (behind Ingress) / `{{.Name}}.{{.Namespace}}.{{.Domain}}` (standalone) | Override URL format in `config-network` |
| `SHORT_URLS` | `false` (auto `true` behind Ingress) | Set `true` (or pass `--short-urls`) for `<app>.<domain>` URLs |
| `OPENSHIFT_URLS` | `false` | Set `true` (or pass `--openshift-urls`) for `<app>-<namespace>.<domain>` URLs (avoids collisions across namespaces) |
| `WITH_SAMPLE` | `false` | Set `true` (or pass `--with-sample`) to deploy `sample-hello.yaml` |
| `WITH_REGISTRY` | `false` | Set `true` (or pass `--with-registry`) to deploy the self-hosted registry |

---

## Using a Custom Wildcard Domain (e.g., `k8s.example.com`)

By default in standalone mode, `install.sh` uses `<EXTERNAL-IP>.sslip.io` so every app resolves without DNS setup. When sharing `ingress-nginx` (Single VIP) or using a custom domain like `k8s.example.com`:

1. **Install with `CUSTOM_DOMAIN`:**
   ```bash
   CUSTOM_DOMAIN=k8s.example.com ./manifests/knative/install.sh --short-urls --with-sample
   ```
   - Generates clean URLs like `http://hello-cloudrun.k8s.example.com` (and `http://<app>.k8s.example.com`), automatically matching a single `*.k8s.example.com` wildcard DNS rule.
   - *(Note: If you deploy apps with the same name in different namespaces, use `--openshift-urls` instead for `<app>-<namespace>.k8s.example.com`.)*

2. **Point Wildcard DNS (`*.k8s.example.com`) to the Single Ingress / Kourier VIP:**
   Check the assigned `EXTERNAL-IP`:
   ```bash
   kubectl -n ingress-nginx get svc ingress-nginx-controller   # or kourier-system/kourier if standalone
   ```
   Then configure DNS in one of these ways:
   - **LAN Router / Pi-hole / AdGuard / `dnsmasq` (recommended for homelab):**
     `address=/k8s.example.com/<EXTERNAL_IP>`
   - **Cloud / External DNS (Route53, Cloudflare, etc.):**
     Create a wildcard `A` record: `*.k8s.example.com` → `<EXTERNAL_IP>`
   - **Quick single-app test (`/etc/hosts` fallback, no wildcard support):**
     `<EXTERNAL_IP> hello-cloudrun.k8s.example.com`

---

## Testing & Cloud Run Workflows

### 1. Call the Deployed Endpoint
```bash
APP_URL=$(kubectl get ksvc hello-cloudrun -o jsonpath='{.status.url}')
echo "Service URL: ${APP_URL}"
curl "${APP_URL}"
```

### 2. Watch Scale-to-Zero & Cold-Start Wakeup
`sample-hello.yaml` configures `autoscaling.knative.dev/window: "20s"` and `min-scale: "0"`.
```bash
# Wait ~20-30s with no traffic -> pod terminates (0/0)
kubectl get pods -w

# Send a request -> Activator holds connection, boots pod (0 -> 1), returns HTTP 200
curl "${APP_URL}"
```

### 3. Deploy Your Own App (`Service`)
```yaml
apiVersion: serving.knative.dev/v1
kind: Service
metadata:
  name: my-api
  namespace: default
spec:
  template:
    metadata:
      annotations:
        autoscaling.knative.dev/min-scale: "0"
        autoscaling.knative.dev/max-scale: "5"
    spec:
      containers:
        - image: docker.io/library/nginx:alpine
          ports:
            - containerPort: 80
```

### 4. Canary / Blue-Green Traffic Splitting
```yaml
spec:
  traffic:
    - revisionName: my-api-00001
      percent: 90
    - revisionName: my-api-00002
      percent: 10
```

---

## Clean Uninstall (Return to Bare Cluster)

To completely remove `hello-cloudrun`, `helloworld`, any local registry + node configs, Kourier, Knative Serving, and all Knative CRDs/namespaces:

```bash
./manifests/knative/uninstall.sh
```

*(If running from a remote control-plane host over SSH: `ssh <USER>@<CONTROL_PLANE_IP> "~/manifests/knative/uninstall.sh && rm -rf ~/manifests/knative"`)*
