# Runbook

Step-by-step deployment, day-2 operations, troubleshooting and teardown.

- [1. Prerequisites](#1-prerequisites)
- [2. Deploy the infrastructure](#2-deploy-the-infrastructure)
- [3. Wire the workload to its identity](#3-wire-the-workload-to-its-identity)
- [4. Bootstrap GitOps](#4-bootstrap-gitops)
- [5. Verify](#5-verify)
- [6. Day-2 operations](#6-day-2-operations)
- [7. Troubleshooting](#troubleshooting)
- [8. Tear down](#8-tear-down)
- [Optional: plan from GitHub Actions (OIDC)](#optional-plan-from-github-actions-oidc)

## 1. Prerequisites

| Tool | Install (Ubuntu / WSL) |
|---|---|
| Azure CLI | `curl -sL https://aka.ms/InstallAzureCLIDeb \| sudo bash` |
| kubectl + kubelogin | `sudo az aks install-cli` (installs both) |
| Terraform ≥ 1.13 | [HashiCorp apt repository](https://developer.hashicorp.com/terraform/install) |
| Helm 3 | [helm.sh install script](https://helm.sh/docs/intro/install/) |
| jq, curl, git | `sudo apt-get install -y jq curl git` |

You also need:

- a subscription where you are **Owner** (the stack creates role assignments)
- your public IP: `curl -s https://api.ipify.org`
- a budget alert on the subscription (recommended)

## 2. Deploy the infrastructure

```bash
az login
az account set --subscription "<subscription name or id>"

cd terraform/environments/dev
cp terraform.tfvars.example terraform.tfvars
# edit: api_server_authorized_ip_ranges = ["<your-ip>/32"]
# small quota? add: dedicated_system_pool = false

terraform init
terraform plan -out=tfplan     # review: about 30 resources to add
terraform apply tfplan         # about 8-12 minutes, mostly the cluster
```

Expected outputs include `cluster_name`, `key_vault_name`, `acr_login_server`, `workload_identity_client_ids` and
`get_credentials_command`.

## 3. Wire the workload to its identity

```bash
cd ../../..                                     # repo root
./scripts/render-workload-env.sh podinfo
```

This writes `gitops/workloads/podinfo/overlays/dev/azure.env` with the managed identity's client ID, the vault name
and the tenant ID. Then create the secret the app reads, and push:

```bash
az keyvault secret set --vault-name "<key_vault_name>" \
  --name podinfo-ui-message --value "Hello from Key Vault via Workload Identity"

git add gitops/workloads/podinfo/overlays/dev/azure.env
git commit -m "chore(podinfo): point dev at its workload identity"
git push
```

> If `az keyvault secret set` returns **Forbidden**, either your IP changed (update the tfvars and apply again) or the
> role assignment is still propagating (wait a minute and retry).

## 4. Bootstrap GitOps

```bash
./scripts/bootstrap-argocd.sh
kubectl -n argocd get applications -w
```

Typical timeline: Argo CD is ready in about 2 minutes, then waves 0 to 20 converge in about 3 to 5 minutes. All
Applications should end **Synced / Healthy**.

Argo CD UI:

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
# browse https://localhost:8080  (user: admin)
```

## 5. Verify

```bash
./scripts/smoke-test.sh
```

| Check | Proves |
|---|---|
| All Applications Synced/Healthy | GitOps converged, waves ordered correctly |
| Gateway has a public address | Envoy Gateway provisioned an Azure Load Balancer |
| HTTP returns 301 | Platform redirect route works |
| podinfo answers over HTTPS | TLS (cert-manager) + HTTPRoute + NetworkPolicy allow path |
| Message contains "Key Vault" | Workload identity → Entra ID → Key Vault → CSI → env var |
| Kyverno denies `nginx:latest` | Admission policy enforced (server-side dry run, nothing created) |

Browser access: add `<gateway-ip> podinfo.lab.internal` to your hosts file and open `https://podinfo.lab.internal`.

## 6. Day-2 operations

### Upgrade an add-on (for example Kyverno)

Change `targetRevision` in `gitops/root/kyverno.yaml`, read the chart's upgrade notes, and open a PR. After the
merge, Argo CD syncs it. Roll back by reverting the commit.

### Upgrade Argo CD

Change `targetRevision` in `gitops/root/argocd.yaml` **and** `ARGOCD_CHART_VERSION` in `scripts/bootstrap-argocd.sh`
(CI fails if they differ).

### Release a new app version

Change `newTag` (or use a digest) in `gitops/workloads/podinfo/overlays/dev/kustomization.yaml`. The rolling update
uses `maxUnavailable: 0`, and the PDB keeps one replica serving during node drains.

### Add a new sample workload (hand-edited)

1. Copy `gitops/workloads/podinfo` to `gitops/workloads/<app>` and adjust it.
2. Add the namespace to the `workloads` AppProject destinations in `gitops/root/projects.yaml`.
3. If it needs Azure access, add it to `var.workloads` in Terraform and apply, then run
   `./scripts/render-workload-env.sh <app>`.
4. Open a PR. The ApplicationSet creates `<app>-dev` automatically, and CI fails if step 2 or 3 is missing.

### Onboard a CI-delivered app

This is how [orders-api](https://github.com/Urchman104u/orders-api) was added. Its environment folders already
exist in `gitops/apps/orders-api`; for a new service, copy them and rename.

1. **Registry.** Point the environments at this platform's ACR and get the values for the next steps:
   ```bash
   ./scripts/onboard-app.sh orders-api
   git add gitops/apps/orders-api && git commit -m "chore(orders-api): use registry <acr>" && git push
   ```
2. **Pipeline identity.** In Azure DevOps, create an Azure Resource Manager service connection with **workload
   identity federation** (no secret). Find its service principal's **object ID** (Entra ID > Enterprise
   applications), then add to `terraform.tfvars` and apply:
   ```hcl
   delivery_pipelines = {
     orders-api = {
       principal_id = "<object id>"
       namespaces   = ["orders-api-dev", "orders-api-prod"]
     }
   }
   ```
   That grants AcrPush, Cluster User and AKS RBAC Writer on those two namespaces, nothing else.
3. **Approval.** The namespaces must be listed under the `apps` AppProject in `gitops/root/projects.yaml`
   (already true for orders-api). CI rejects a folder whose namespace the project does not allow.
4. **First sync.** Argo CD creates `orders-api-dev` and `orders-api-prod`. The pods show `ImagePullBackOff`
   until the pipeline's first run: the manifest still holds the `:bootstrap` placeholder tag. That is expected.
5. **Agent.** The API server only accepts the authorized IP ranges, so register a self-hosted Azure Pipelines
   agent on a machine inside them (your WSL works), in a pool named `lab-agents`, with `az`, `kubectl`,
   `kubelogin`, `docker` and `git` installed.
6. **Run.** Push to the app's `dev` branch. Watch Promote commit to `gitops/apps/orders-api/sandbox/dev` and
   VerifyRollout wait for Argo CD. Then `curl -k --resolve orders-api-dev.lab.internal:443:<gateway-ip> https://orders-api-dev.lab.internal/api/orders`.

**Roll back** a CI-delivered app by reverting the Promote commit in this repo. Argo CD deploys the previous
digest; no pipeline run or image rebuild is needed.

### Rotate the app secret

```bash
az keyvault secret set --vault-name <kv> --name podinfo-ui-message --value "<new value>"
# the CSI driver refreshes the mounted file and the mirrored Secret within ~2 minutes;
# env vars are read at start-up, so restart to pick it up:
kubectl -n podinfo rollout restart deployment/podinfo
```

### Kubernetes upgrades

Patch versions are applied automatically (`automatic_upgrade_channel = "patch"`) and node images weekly (`NodeImage`),
both in the Sunday 02:00 window. For a minor upgrade, change `kubernetes_version` (for example `"1.37"`), then
`terraform plan` / `apply`. Check deprecated APIs first in the AKS portal under **Diagnose and solve problems**.

### Break-glass access

There is no local admin account by design. If Entra ID group membership is broken, an Owner of the subscription can
grant themselves **Azure Kubernetes Service RBAC Cluster Admin** on the cluster resource.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `terraform apply`: quota exceeded | Regional vCPU quota (free trials: 4) | `dedicated_system_pool = false`, or request more quota |
| `terraform apply`: `MissingSubscriptionRegistration` | Resource provider not registered yet | Re-run apply; the provider registers the list in `versions.tf` |
| `kubectl`: `Unauthorized` / device login loop | Kubeconfig not converted | `kubelogin convert-kubeconfig -l azurecli` |
| `kubectl`: timeout | Your IP changed | Update `api_server_authorized_ip_ranges` and apply |
| `envoy-gateway` stuck OutOfSync on CRDs | Client-side apply size limit | Already uses `ServerSideApply=true`; press **Sync** once more |
| `cert-manager` logs "gateway api not found" | It started before the CRDs existed | `kubectl -n cert-manager rollout restart deploy/cert-manager` |
| Gateway has no address | Load balancer still provisioning, or NSG blocks it | `kubectl -n gateway-system describe gateway public`; check the NSG rules on the node subnets |
| podinfo `CreateContainerConfigError` | Secret `podinfo-kv` not created yet | Check the Key Vault secret exists, `azure.env` was pushed, and `kubectl -n podinfo describe pod` events |
| CSI mount `AADSTS70021` / `AADSTS700213` | Federated subject mismatch | Namespace or ServiceAccount name differs from `var.workloads`; CI cross-checks this |
| CSI mount `403 Forbidden` from Key Vault | Role not propagated, or DNS not resolving the private IP | Wait for RBAC; check `nslookup <kv>.vault.azure.net` from a debug pod returns 10.40.2.x |
| Kyverno denies a platform chart | Namespace not in the exclusion list | Add it to the `namespaceSelector` in every policy (and the validator's list) |

## 8. Tear down

```bash
terraform -chdir=terraform/environments/dev destroy
```

Destroy removes both resource groups (yours and the AKS-managed node group, including the Gateway's load balancer).
The Key Vault stays soft-deleted for 7 days at no cost; purge protection prevents an early purge, and the random name
suffix means the next deployment never collides with it.

## Optional: plan from GitHub Actions (OIDC)

The `terraform-plan` workflow runs a real plan on every PR that touches `terraform/`, with no stored secret:

1. Create an Entra app registration (or a user-assigned identity) and grant it **Reader** on the subscription
   (plan only needs read access).
2. Add a federated credential for `repo:<you>/aks-gitops-platform:environment:dev`.
3. In GitHub: create the environment `dev`; add the secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and
   `AZURE_SUBSCRIPTION_ID`; add the variables `AZURE_OIDC_ENABLED=true` and `OPERATOR_CIDR=<your-ip>/32`.
4. Configure a remote backend (`backend.hcl.example`) so the plan sees real state.
