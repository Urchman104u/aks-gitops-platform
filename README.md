# AKS GitOps Platform

[![ci](https://github.com/Urchman104u/aks-gitops-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/Urchman104u/aks-gitops-platform/actions/workflows/ci.yml)
![Terraform](https://img.shields.io/badge/Terraform-%E2%89%A51.13-844FBA?logo=terraform&logoColor=white)
![AzureRM](https://img.shields.io/badge/azurerm-5.16-0078D4?logo=microsoftazure&logoColor=white)
![Kubernetes](https://img.shields.io/badge/AKS-1.36-326CE5?logo=kubernetes&logoColor=white)
![Argo CD](https://img.shields.io/badge/Argo_CD-3.6-EF7B4D?logo=argo&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)

A production-style **Azure Kubernetes Service platform** built with Terraform and run entirely with **GitOps (Argo CD)**.
Terraform builds what lives *outside* the cluster. Git, through Argo CD, owns everything *inside* it: ingress, TLS,
policy and applications. After a one-time bootstrap, nothing is ever applied to the cluster by hand.

![Architecture](docs/images/architecture.png)

## What it demonstrates

| Area | Implementation |
|---|---|
| **Infrastructure as Code** | Terraform ≥ 1.13, AzureRM 5.16, three reusable modules (`network`, `aks`, `workload-identity`), offline `terraform test` suite with mocked providers |
| **Cluster identity & access** | Microsoft Entra ID auth with **Azure RBAC**, **local accounts disabled** (no static admin kubeconfig), API server limited to authorized IPs |
| **Networking** | Azure CNI **Overlay** with the **Cilium** data plane and network policy, NSG per subnet, private endpoint for Key Vault |
| **GitOps** | Argo CD **app-of-apps** with sync waves, three AppProjects as RBAC boundaries, Argo CD **manages its own upgrades**, ApplicationSet that turns a folder into an app |
| **Ingress** | **Gateway API** with Envoy Gateway (ingress-nginx is retired), shared platform Gateway, per-team HTTPRoutes, HTTP→HTTPS redirect |
| **TLS** | cert-manager with a lab CA chain (no domain needed), Let's Encrypt issuer ready for a real domain |
| **Secrets** | **Workload Identity** federation + Secrets Store CSI driver: the app reads Key Vault with **no client secret anywhere** |
| **Policy as code** | Kyverno 1.20 **CEL ValidatingPolicies** in Deny mode (pinned images, requests/limits, probes, hardened security context), cosign signature policy ready |
| **Workload hardening** | Pod Security `restricted`, default-deny NetworkPolicies, read-only root FS, non-root, HPA + PDB + topology spread |
| **App delivery (v1.1.0)** | CI-promoted services in `gitops/apps`: the [pipeline templates](https://github.com/Urchman104u/azure-pipelines-templates) commit an image **digest**, Argo CD deploys it; each pipeline identity gets **AcrPush + AKS RBAC Writer on its own namespaces only** |
| **Day-2 operations** | Patch-channel auto-upgrade and NodeImage OS updates in a maintenance window, Container Insights, control plane audit logs, smoke tests, runbook |
| **CI** | Terraform fmt/validate/test, TFLint, Checkov (SARIF), yamllint, `kustomize build`, kubeconform against CRD schemas, ShellCheck, and a custom **cross-layer validator** with 38 unit tests |

## Repository layout

```text
terraform/
  modules/
    network/              VNet, subnets, NSG per subnet, web rules only where needed
    aks/                  cluster, node pools, identities, maintenance, diagnostics
    workload-identity/    managed identity + federated credential + role assignments
  environments/dev/       composes the modules, Key Vault, ACR, Log Analytics; tests/
gitops/
  bootstrap/              Argo CD Helm values + the root Application (the only manual apply)
  root/                   app-of-apps: AppProjects and one Application per component
  platform/
    values/               Helm values for Envoy Gateway, cert-manager, Kyverno
    config/               GatewayClass, Gateway, issuers, certificates
    policies/             Kyverno ValidatingPolicies (optional/ = signature verification)
  workloads/
    podinfo/base          Deployment, Service, HPA, PDB, NetworkPolicies, HTTPRoute, SecretProviderClass
    podinfo/overlays/dev  image pin + environment values injected from Terraform outputs
  apps/                   services promoted by CI pipelines (v1.1.0)
    orders-api/sandbox/dev   namespace orders-api-dev: app base at a tag + pipeline-managed image digest
    orders-api/prod          namespace orders-api-prod (promoted after an approval)
scripts/                  bootstrap-argocd.sh, render-workload-env.sh, onboard-app.sh, smoke-test.sh
tests/                    validate_repo.py (cross-layer checks) + unit tests
docs/                     architecture, ADRs, runbook, cost, interview breakdown
```

## Quick start

**Prerequisites:** an Azure subscription you can spend a little on, plus `az`, `terraform` ≥ 1.13, `kubectl`,
`kubelogin`, `helm` and `jq`. On Windows, run everything from WSL (Ubuntu).

```bash
# 1. Infrastructure (about 10 minutes)
az login
cd terraform/environments/dev
cp terraform.tfvars.example terraform.tfvars    # set your public IP: curl -s https://api.ipify.org
terraform init
terraform plan -out=tfplan
terraform apply tfplan
cd -

# 2. Point the app at its identity and create the secret it reads
./scripts/render-workload-env.sh podinfo        # writes overlays/dev/azure.env
az keyvault secret set --vault-name "$(terraform -chdir=terraform/environments/dev output -raw key_vault_name)" \
  --name podinfo-ui-message --value "Hello from Key Vault via Workload Identity"
git add gitops/workloads/podinfo/overlays/dev/azure.env && git commit -m "chore: dev identity" && git push

# 3. Hand the cluster to GitOps (about 5 minutes)
./scripts/bootstrap-argocd.sh
kubectl -n argocd get applications -w

# 4. Prove it works
./scripts/smoke-test.sh

# 5. Tear down when finished
terraform -chdir=terraform/environments/dev destroy
```

Using a fork? Replace `Urchman104u/aks-gitops-platform` in `gitops/` and `tests/validate_repo.py` with your repository.
The full walkthrough, with what to expect at each step and how to fix common problems, is in [docs/RUNBOOK.md](docs/RUNBOOK.md).

## How a change flows

1. A developer opens a pull request, for example to bump the podinfo image tag in `overlays/dev/kustomization.yaml`.
2. CI renders every kustomization, validates it against Kubernetes and CRD schemas, and runs the cross-checks
   (pinned image, probes, limits, the HTTPRoute attaches to a real listener, and so on).
3. After the merge, Argo CD notices the new commit and syncs the `podinfo-dev` Application.
4. Kyverno re-checks the Deployment at admission. A rolling update with `maxUnavailable: 0` and a PDB keeps the app serving.
5. If someone changes the cluster by hand, Argo CD's self-heal puts Git's version back.

## Delivering an app with CI

[orders-api](https://github.com/Urchman104u/orders-api) is delivered onto this platform by the shared
[Azure Pipelines templates](https://github.com/Urchman104u/azure-pipelines-templates):

```text
push to dev ──► build + test (inside docker build) ──► Trivy gate ──► push to ACR ──► [sign]
            ──► write ConfigMap orders-api-config (namespace orders-api-dev)
            ──► commit the image DIGEST to gitops/apps/orders-api/sandbox/dev/deployment.yaml  [skip ci]
            ──► Argo CD (ApplicationSet apps-sandbox) syncs ──► pipeline waits for that digest + rollout
push to main ─► same, into gitops/apps/orders-api/prod after an approval on the Azure DevOps environment
```

- **Separation of duties.** The pipeline never runs `kubectl apply`. It can push images, write one ConfigMap and
  read rollout status in its own namespaces (`delivery_pipelines` in Terraform). Everything else comes from Git.
- **Two owners, one folder.** The app repo owns the manifests' shape (`deploy/base`, pulled at a release tag); this
  repo owns the namespace, hostname and the promoted digest.
- **Onboarding is a reviewed PR.** A new namespace must be added to the `apps` AppProject; the validator fails CI
  if a folder targets a namespace the project does not allow, or holds an image line the pipeline cannot rewrite.

Steps: [docs/RUNBOOK.md](docs/RUNBOOK.md#onboard-a-ci-delivered-app). Why: [ADR 0008](docs/adr/0008-ci-promoted-apps-in-the-platform-repo.md).

## Design decisions

Each decision is written up as an Architecture Decision Record in [docs/adr](docs/adr):

| ADR | Decision |
|---|---|
| [0001](docs/adr/0001-gitops-with-argocd-app-of-apps.md) | Argo CD app-of-apps, with Terraform stopping at the cluster boundary |
| [0002](docs/adr/0002-gateway-api-with-envoy-gateway.md) | Gateway API with Envoy Gateway instead of ingress-nginx |
| [0003](docs/adr/0003-azure-cni-overlay-with-cilium.md) | Azure CNI Overlay with the Cilium data plane |
| [0004](docs/adr/0004-workload-identity-and-csi-for-secrets.md) | Workload identity and the CSI driver for secrets |
| [0005](docs/adr/0005-entra-only-access-and-public-api-allowlist.md) | Entra-only cluster access and a public API locked to authorized IPs |
| [0006](docs/adr/0006-kyverno-cel-policies.md) | Kyverno CEL policies in Deny mode, platform namespaces excluded |
| [0007](docs/adr/0007-lab-cost-trade-offs.md) | Lab cost trade-offs and what production changes |
| [0008](docs/adr/0008-ci-promoted-apps-in-the-platform-repo.md) | CI-promoted apps live in this repo, with least-privilege pipeline identities |

## Cost

Roughly **US$0.24 per hour** with the default two-pool layout, or **US$0.14 per hour** with `dedicated_system_pool = false`.
That is under US$1 for a four-hour session if you destroy afterwards. See [docs/COST.md](docs/COST.md) for the breakdown and guard rails.

## Testing

| Layer | Tool | Runs |
|---|---|---|
| Terraform | `terraform fmt`, `validate`, `test` (14 runs, mocked providers) | CI, `make test` |
| Terraform | TFLint (azurerm ruleset), Checkov | CI |
| Manifests | yamllint, `kubectl kustomize`, kubeconform (Kubernetes + CRD schemas) | CI, `make kustomize` |
| Cross-layer | `tests/validate_repo.py` + 38 unit tests | CI, pre-commit |
| Scripts | ShellCheck | CI, pre-commit |
| Live cluster | `scripts/smoke-test.sh` | after bootstrap |

## Roadmap

- Private cluster with a self-hosted runner or Azure Bastion for `kubectl`
- Renovate for Helm chart and image versions (Dependabot covers Actions and Terraform today)
- Observability stack: Managed Prometheus, Grafana dashboards as code, SLO alerts
- Second environment (`prod`) with zones, the Standard tier and Deny-mode image signature verification
- Argo CD SSO through Entra ID, with the local admin account disabled

## Related projects

- [azure-pipelines-templates](https://github.com/Urchman104u/azure-pipelines-templates): the CI/CD side. It builds, scans,
  signs and promotes images by digest into this repository's `gitops/apps`.
- [orders-api](https://github.com/Urchman104u/orders-api): the service delivered end to end onto this platform.
- [azure-private-windows-vm-iac](https://github.com/Urchman104u/azure-private-windows-vm-iac): Terraform + Ansible for a private Windows VM.

## License

[MIT](LICENSE)
