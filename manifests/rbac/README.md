# DIY Kubernetes Users & "IAM Roles" (RBAC)

Unlike AWS IAM or Google Cloud IAM, **Kubernetes has no built-in User database**. Instead, it separates:
- **Authentication (Who are you?):** X.509 client certificates (for human users) or `ServiceAccount` tokens (for Pods/CI pipelines).
- **Authorization (What can you do?):** Kubernetes **RBAC** (`Role`, `ClusterRole`, `RoleBinding`, `ClusterRoleBinding`).

---

## Cloud IAM ↔ Kubernetes Mapping

| Cloud IAM (AWS / GCP) | Kubernetes Equivalent |
| :--- | :--- |
| **IAM User** (Human) | **X.509 Client Certificate User** (`CN=<username>`, `O=<group>`) signed by Kubernetes CSR API |
| **IAM Service Account / App Role** | Kubernetes **`ServiceAccount`** (bound to Pods or short-lived `kubectl create token`) |
| **IAM Policy / Role** (Namespace) | **`Role`** (permissions inside one namespace) |
| **IAM Policy / Role** (Cluster) | **`ClusterRole`** (permissions cluster-wide, or reusable template across namespaces) |
| **IAM Policy Binding / Attachment** | **`RoleBinding`** (namespace-scoped) or **`ClusterRoleBinding`** (cluster-wide) |

---

## Directory Contents

| File | Purpose |
| :--- | :--- |
| [roles.yaml](./roles.yaml) | Reusable RBAC "IAM Policies": `ns-developer`, `ns-readonly`, `cluster-viewer`, and `ci-deployer` ServiceAccount |
| [create-user.sh](./create-user.sh) | Creates a real Kubernetes user via `CertificateSigningRequest`, binds a role, and outputs `<username>.kubeconfig` |
| [delete-user.sh](./delete-user.sh) | Revokes bindings, deletes CSR, and cleans local keys/certs under `certs/` (gitignored) |

---

## Option 1: Quick Automated Setup (Scripts)

Ensure your admin `KUBECONFIG` is active first:
```bash
export KUBECONFIG=~/k8s-terraform/kubeconfig
```

1. **Create a Namespace Developer (`alice` in `default`):**
   ```bash
   ./manifests/rbac/create-user.sh alice developers default ns-developer
   ```
2. **Create a Read-Only Auditor (`bob` in `people-app`):**
   ```bash
   ./manifests/rbac/create-user.sh bob auditors people-app ns-readonly
   ```
3. **Create a Cluster-Wide Observer (`viewer` across all namespaces):**
   ```bash
   ./manifests/rbac/create-user.sh viewer ops "" cluster-viewer
   ```

### Test the New User's Permissions
```bash
export KUBECONFIG=./manifests/rbac/certs/alice/alice.kubeconfig

# List everything Alice is allowed to do
kubectl auth can-i --list

# Allowed: manage pods/deployments in 'default'
kubectl get pods
kubectl auth can-i create deployments -n default   # yes

# Denied: read Secrets, view Nodes, or touch other namespaces
kubectl auth can-i get secrets -n default        # no
kubectl auth can-i get nodes                     # no
kubectl auth can-i get pods -n kube-system       # no
```

### Clean Up a User
```bash
export KUBECONFIG=~/k8s-terraform/kubeconfig
./manifests/rbac/delete-user.sh alice default ns-developer
```

---

## Option 2: Step-by-Step Manual DIY Guide (Under the Hood)

Follow these manual steps to learn how Kubernetes signs users and enforces RBAC without scripts:

### Step 1: Generate Private Key & CSR
```bash
mkdir -p manifests/rbac/certs/devuser
openssl genrsa -out manifests/rbac/certs/devuser/devuser.key 2048
openssl req -new -key manifests/rbac/certs/devuser/devuser.key \
  -out manifests/rbac/certs/devuser/devuser.csr \
  -subj "/CN=devuser/O=developers"
```
- `/CN=devuser` becomes the Kubernetes **Username**.
- `/O=developers` becomes the Kubernetes **Group** (you can bind RBAC roles to `kind: Group` too!).

### Step 2: Submit & Approve Kubernetes `CertificateSigningRequest`
```bash
CSR_B64=$(base64 < manifests/rbac/certs/devuser/devuser.csr | tr -d '\r\n')

cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: user-devuser
spec:
  request: ${CSR_B64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 8640000
  usages:
    - client auth
EOF

# Admin approves the CSR -> kube-controller-manager signs it with the cluster CA
kubectl certificate approve user-devuser

# Extract the signed certificate
kubectl get csr user-devuser -o jsonpath='{.status.certificate}' | base64 -d > manifests/rbac/certs/devuser/devuser.crt
```

### Step 3: Create an "IAM Role" (`Role` or `ClusterRole`) & Attach (`RoleBinding`)
Apply the reusable templates from [roles.yaml](./roles.yaml) and attach `ns-developer` to `devuser` in namespace `default`:
```bash
kubectl apply -f manifests/rbac/roles.yaml
kubectl create rolebinding devuser-developer \
  --clusterrole=ns-developer \
  --user=devuser \
  -n default
```

### Step 4: Verify Using `--as` Impersonation (Admin Quick Check)
```bash
kubectl auth can-i create deployments -n default --as=devuser --as-group=developers   # yes
kubectl auth can-i get secrets -n default --as=devuser --as-group=developers         # no
```

---

## Option 3: Application / CI-CD "IAM Roles" (`ServiceAccount`)

For workloads inside Pods or CI/CD pipelines, **never use human certificates**—use a `ServiceAccount` instead:

1. **Bind `ServiceAccount` to a Pod (Auto-mounted IAM Role):**
   ```yaml
   spec:
     serviceAccountName: ci-deployer
     containers:
       - name: runner
         image: bitnami/kubectl:latest
   ```
2. **Generate a Short-Lived API Token for CI/CD (e.g., GitHub Actions):**
   ```bash
   kubectl create token ci-deployer -n default --duration=1h
   ```
3. **Test `ci-deployer` permissions:**
   ```bash
   kubectl auth can-i --list --as=system:serviceaccount:default:ci-deployer -n default
   ```
