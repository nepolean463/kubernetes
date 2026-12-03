# Hands-On Lab: Deploying a Containerized Node.js App to "Cloud Run" on Kubernetes

This lab mirrors the classic Google Cloud Run + Artifact Registry exercise using modern versions (**Node.js 22 LTS**, **Express 5**, **Knative Serving v1.24.1**, **Kourier v1.24.2**, and a self-hosted **OCI Container Registry**).

Everything is temporary and self-contained: when you finish, one command removes the registry, container configs, Knative, and sample apps so your cluster remains spotless.

---

## Lab Architecture

| GCP Component | Local Kubernetes Equivalent |
| :--- | :--- |
| Cloud Run API (`run.googleapis.com`) | Knative Serving (`knative-serving`) + Kourier (`192.168.1.222.sslip.io`) |
| Artifact Registry API (`artifactregistry.googleapis.com`) | Self-hosted `registry:2.8.3` in `artifact-registry` namespace (NodePort `30500`, optional LB `192.168.1.223`) |
| `docker push <region>-docker.pkg.dev/...` | `docker push localhost:5000/my-repository/helloworld:v1` (zero host Docker config edits needed) |
| Node.js Express App | Updated to **Node 22 Alpine** + **Express `^5.1.0`** in [lab-helloworld/](./lab-helloworld/) |

---

## Task 1. "Enable APIs" (Install Knative + Kourier + Local Artifact Registry)

### On This KVM Lab Cluster (from your host machine):
```bash
scp -r manifests/knative ubuntu@192.168.1.210:~/manifests/
ssh ubuntu@192.168.1.210 "KOURIER_LB_IP=192.168.1.222 REGISTRY_LB_IP=192.168.1.223 ~/manifests/knative/install.sh --with-registry"
```

### On Any Other Kubernetes Cluster (with local `kubectl`):
```bash
./manifests/knative/install.sh --with-registry
```

Set convenience variables in your terminal:
```bash
export REGISTRY="localhost:5000"
export REPO="my-repository"
```

---

## Task 2. Inspect the Modern Node.js 22 + Express 5 Application

The updated app files live in [manifests/knative/lab-helloworld/](./lab-helloworld/):
- [package.json](./lab-helloworld/package.json) — Uses `"express": "^5.1.0"` and Node `>=22`
- [index.js](./lab-helloworld/index.js) — Listens on `process.env.PORT || 8080`, returns `Hello ${NAME}!` plus the active Knative revision and pod name, and exposes `/healthz`
- [Dockerfile](./lab-helloworld/Dockerfile) — Uses `node:22-alpine` and runs as non-root `USER node`

---

## Task 3. Open the Local Registry Tunnel (Artifact Registry Access)

Because Docker trusts `localhost:5000` over HTTP automatically (requiring zero changes to `/etc/docker/daemon.json`), open a tunnel in the background:

- **In this KVM lab (via SSH to `k8s-cp-1`, port-forwarding NodePort `30500`):**
  ```bash
  ssh -fN -L 5000:127.0.0.1:30500 ubuntu@192.168.1.210
  ```
- **On any other cluster with local `kubectl`:**
  ```bash
  kubectl -n artifact-registry port-forward svc/artifact-registry 5000:5000 &
  ```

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
   # On this KVM lab:
   ssh ubuntu@192.168.1.210 "kubectl apply -f ~/manifests/knative/lab-helloworld/service.yaml && kubectl wait ksvc/helloworld --for=condition=Ready --timeout=90s"

   # Or on any cluster with local kubectl:
   kubectl apply -f service.yaml
   kubectl wait ksvc/helloworld --for=condition=Ready --timeout=90s
   ```

2. Get the URL and test it:
   ```bash
   # Example: http://helloworld.default.192.168.1.222.sslip.io
   curl http://helloworld.default.192.168.1.222.sslip.io
   # Output: Hello World! (revision: helloworld-00001, pod: ...)
   ```

3. **Optional — Roll Out Revision 2 (Env Update & Traffic Split):**
   Update `NAME` from `"World"` to `"Kubernetes"` in `service.yaml` and re-apply to create `helloworld-00002`, or watch pods scale down to `0` after 20s of inactivity and wake up on your next `curl`!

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

# 3. Run registry garbage collection (optional if you're keeping the registry running)
ssh ubuntu@192.168.1.210 "kubectl -n artifact-registry exec deploy/artifact-registry -- registry garbage-collect /etc/docker/registry/config.yml"
```

### B. Full Clean Teardown Before Cluster Shutdown
Remove `helloworld`, the local registry, `registry-node-trust` (`hosts.toml` on every node), Kourier, Knative Serving, and all CRDs/namespaces:

```bash
# Close the local port-forward/SSH tunnel (if open)
pkill -f "5000:127.0.0.1:30500" || true

# On this KVM lab:
ssh ubuntu@192.168.1.210 "~/manifests/knative/uninstall.sh && rm -rf ~/manifests/knative"

# Or on any cluster with local kubectl:
./manifests/knative/uninstall.sh
```

---

## Troubleshooting (For Other Clusters)

- **`ImagePullBackOff: dial tcp 127.0.0.1:5000: connect: connection refused`:**
  On `containerd 2.x` nodes where `/etc/containerd/config.toml` defaults to `config_path = '/etc/containerd/certs.d:/etc/docker/certs.d'`, CRI may ignore `hosts.toml` if `/etc/docker/certs.d` does not exist. Fix by setting a single `config_path` in `/etc/containerd/conf.d/99-registry-certs.toml` (already automated in this repo's Ansible/cloud-init) and restarting `containerd`:
  ```toml
  version = 3
  [plugins."io.containerd.cri.v1.images".registry]
    config_path = "/etc/containerd/certs.d"
  ```
