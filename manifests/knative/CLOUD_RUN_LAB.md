# Hands-On Lab: Deploying a Containerized Node.js App to "Cloud Run" on Kubernetes

This lab mirrors the classic Google Cloud Run + Artifact Registry exercise using modern versions (**Node.js 22 LTS**, **Express 5**, **Knative Serving v1.24.1**, **Kourier v1.24.2**, and a self-hosted **OCI Container Registry**).

Everything is portable, temporary, and self-contained: when you finish, one command removes the registry, container configs, Knative, and sample apps so your cluster remains spotless.

---

## Lab Architecture

| GCP Component | Local Kubernetes Equivalent |
| :--- | :--- |
| Cloud Run API (`run.googleapis.com`) | Knative Serving (`knative-serving`) + Kourier (`<EXTERNAL-IP>.sslip.io`) |
| Artifact Registry API (`artifactregistry.googleapis.com`) | Self-hosted `registry:2.8.3` in `artifact-registry` namespace (NodePort `30500` + LoadBalancer) |
| `docker push <region>-docker.pkg.dev/...` | `docker push localhost:5000/my-repository/helloworld:v1` (zero host Docker config edits needed) |
| Node.js Express App | Updated to **Node 22 Alpine** + **Express `^5.1.0`** in [lab-helloworld/](./lab-helloworld/) |

---

## Prerequisites

- A Kubernetes cluster with `kubectl` configured locally (plus a LoadBalancer controller such as MetalLB, ServiceLB, or Cloud LB).
- `docker` installed on your workstation to build and push the sample container image.

---

## Task 1. "Enable APIs" (Install Knative + Kourier + Local Artifact Registry)

Run from the root of this repository using your active `kubectl` context:

```bash
./manifests/knative/install.sh --with-registry
```

*(Optional: Use a custom wildcard domain such as `k8s.example.com` for clean `http://helloworld.k8s.example.com` URLs:
`CUSTOM_DOMAIN=k8s.example.com ./manifests/knative/install.sh --short-urls --with-registry` — see [README.md](./README.md#using-a-custom-wildcard-domain-eg-k8sexamplecom) for wildcard DNS setup.)*
*(Optional: If using MetalLB in standalone mode and you want a fixed IP from your pool, pass `KOURIER_LB_IP=<LB_IP>`.)*

<details>
<summary>Alternative: If kubectl is only configured on a remote control-plane node</summary>

```bash
scp -r manifests/knative <USER>@<CONTROL_PLANE_IP>:~/manifests/
ssh <USER>@<CONTROL_PLANE_IP> "~/manifests/knative/install.sh --with-registry"
```

</details>

---

## Task 2. Inspect the Modern Node.js 22 + Express 5 Application

The updated app files live in [manifests/knative/lab-helloworld/](./lab-helloworld/):
- [package.json](./lab-helloworld/package.json) — Uses `"express": "^5.1.0"` and Node `>=22`
- [index.js](./lab-helloworld/index.js) — Listens on `process.env.PORT || 8080`, returns `Hello ${NAME}!` plus the active Knative revision and pod name, and exposes `/healthz`
- [Dockerfile](./lab-helloworld/Dockerfile) — Uses `node:22-alpine` and runs as non-root `USER node`

---

## Task 3. Open the Local Registry Tunnel (Artifact Registry Access)

Because Docker trusts `localhost:5000` over HTTP automatically (requiring zero changes to `/etc/docker/daemon.json`), forward local port `5000` to the in-cluster registry:

```bash
kubectl -n artifact-registry port-forward svc/artifact-registry 5000:5000 &
```

*(If `kubectl` is only on a remote control-plane host, forward NodePort `30500` over SSH instead: `ssh -fN -L 5000:127.0.0.1:30500 <USER>@<CONTROL_PLANE_IP>`.)*

Verify the registry responds:
```bash
curl -s http://localhost:5000/v2/_catalog
# {"repositories":[]}
```

---

## Task 4. Containerize & Push to Your Local Registry

```bash
cd manifests/knative/lab-helloworld

# Build the container image
docker build -t localhost:5000/my-repository/helloworld:v1 .

# Push to the in-cluster Artifact Registry
docker push localhost:5000/my-repository/helloworld:v1

# Verify it exists in the registry
curl -s http://localhost:5000/v2/_catalog
curl -s http://localhost:5000/v2/my-repository/helloworld/tags/list
```

*(Every cluster node automatically pulls `localhost:5000/...` via `http://127.0.0.1:30500` configured by the temporary `registry-node-trust` DaemonSet.)*

---

## Task 5. Deploy to "Cloud Run" (Knative Serving)

1. Deploy [lab-helloworld/service.yaml](./lab-helloworld/service.yaml):
   ```bash
   kubectl apply -f service.yaml
   kubectl wait ksvc/helloworld --for=condition=Ready --timeout=90s
   ```

2. Get the auto-generated URL and test it:
   ```bash
   APP_URL=$(kubectl get ksvc helloworld -o jsonpath='{.status.url}')
   echo "App URL: ${APP_URL}"
   curl "${APP_URL}"
   # Output: Hello World! (revision: helloworld-00001, pod: ...)
   ```

3. **Optional — Roll Out Revision 2 (Env Update & Scale-to-Zero):**
   Update `NAME` from `"World"` to `"Kubernetes"` in `service.yaml` and re-apply to create `helloworld-00002`, or run `kubectl get pods -w` to watch pods scale down to `0` after 20s of inactivity and wake up on your next `curl`.

---

## Task 6. Delete Unneeded Images & Clean Up Cluster

### A. Delete an Image Tag from the Local Registry (matches GCP image deletion)
```bash
# 1. Fetch the image manifest/index digest
DIGEST=$(curl -sI \
  -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json" \
  http://localhost:5000/v2/my-repository/helloworld/manifests/v1 \
  | awk -F': ' '/Docker-Content-Digest/ {print $2}' | tr -d '\r')

echo "Digest: ${DIGEST}"

# 2. Delete the manifest
curl -i -X DELETE "http://localhost:5000/v2/my-repository/helloworld/manifests/${DIGEST}"

# 3. Run registry garbage collection (optional if keeping the registry running)
kubectl -n artifact-registry exec deploy/artifact-registry -- registry garbage-collect /etc/docker/registry/config.yml
```

### B. Full Clean Teardown Before Cluster Shutdown
Remove `helloworld`, the local registry, `registry-node-trust` (`hosts.toml` on every node), Kourier, Knative Serving, and all CRDs/namespaces:

```bash
# Close the local port-forward or SSH tunnel (if open)
pkill -f "port-forward svc/artifact-registry 5000:5000" || true
pkill -f "5000:127.0.0.1:30500" || true

# Uninstall everything cleanly (from repository root)
./manifests/knative/uninstall.sh
```

*(If running on a remote control-plane host over SSH: `ssh <USER>@<CONTROL_PLANE_IP> "~/manifests/knative/uninstall.sh && rm -rf ~/manifests/knative"`.)*

---

## Troubleshooting (For Other Clusters)

- **`ImagePullBackOff: dial tcp 127.0.0.1:5000: connect: connection refused`:**
  On `containerd 2.x` nodes where `/etc/containerd/config.toml` defaults to `config_path = '/etc/containerd/certs.d:/etc/docker/certs.d'`, CRI may ignore `hosts.toml` if `/etc/docker/certs.d` does not exist. Fix by setting a single `config_path` in `/etc/containerd/conf.d/99-registry-certs.toml` (already automated in this repo's Ansible/cloud-init) and restarting `containerd`:
  ```toml
  version = 3
  [plugins."io.containerd.cri.v1.images".registry]
    config_path = "/etc/containerd/certs.d"
  ```
