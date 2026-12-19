# Architecture

![Architecture](images/architecture.png)

## Ownership boundary

| Layer | Owner | Source of truth | Change mechanism |
|---|---|---|---|
| Azure resources (network, AKS, identities, Key Vault, ACR, Log Analytics) | Terraform | `terraform/` | PR, then `terraform plan` / `apply` (plan can run in GitHub Actions with OIDC) |
| Argo CD itself | Argo CD | `gitops/root/argocd.yaml` + `gitops/bootstrap/argocd-values.yaml` | PR, then auto-sync |
| Cluster add-ons and policies | Argo CD (`platform` project) | `gitops/root/*.yaml`, `gitops/platform/` | PR, then auto-sync |
| Sample workloads | Argo CD (`workloads` project, via ApplicationSet) | `gitops/workloads/<app>/` | PR, then auto-sync |
| CI-delivered apps: shape | App team | App repo `deploy/base`, pulled at a release tag | Release the app repo, then bump `?ref=` here in a PR |
| CI-delivered apps: image | Delivery pipeline (`apps` project, two ApplicationSets) | `gitops/apps/<app>/<env>/deployment.yaml` | Pipeline commits the digest, then auto-sync |
| CI-delivered apps: runtime config | Delivery pipeline | ConfigMap `<app>-config`, written before each rollout | Pipeline parameter `appConfig` |

## Azure resources (dev)

| Resource | Name pattern | Notes |
|---|---|---|
| Resource group | `rg-aksplat-dev` | Plus `rg-aksplat-dev-nodes`, which AKS manages |
| VNet | `vnet-aksplat-dev` (10.40.0.0/16) | Three subnets, NSG per subnet |
| AKS | `aks-aksplat-dev` | Entra + Azure RBAC, local accounts off, CNI Overlay + Cilium, OIDC issuer, workload identity, CSI secrets add-on, Container Insights |
| Control plane identity | `id-aks-aksplat-dev-control-plane` | User-assigned; Network Contributor on the VNet before the cluster exists |
| Container registry | `acraksplatdev<suffix>` | Admin user off; kubelet identity has AcrPull |
| Key Vault | `kv-aksplat-dev-<suffix>` | RBAC mode, purge protection, firewall Deny + operator IPs, private endpoint |
| Private DNS | `privatelink.vaultcore.azure.net` | Linked to the VNet so pods resolve the vault to its private IP |
| Log Analytics | `log-aksplat-dev-<suffix>` | Container Insights and `kube-audit-admin` / `guard` logs (resource-specific tables) |
| Workload identity | `id-aksplat-dev-podinfo` | Federated to `system:serviceaccount:podinfo:podinfo`; Key Vault Secrets User |
| Delivery pipeline grants | per entry in `delivery_pipelines` | AcrPush on the registry, Cluster User on AKS, **AKS RBAC Writer on the app's namespaces only** |

## Request path

```text
client ──HTTPS──> Azure Standard Load Balancer (public IP, created by Envoy Gateway's Service)
        ──> NSG on node subnet (80/443 from Internet allowed)
        ──> Envoy proxy pod (envoy-gateway-system), Gateway gateway-system/public, listener https
              TLS terminated with Secret wildcard-lab-internal-tls (cert-manager, lab CA)
        ──> HTTPRoute podinfo/podinfo (host podinfo.lab.internal)
        ──> NetworkPolicy allow-ingress-from-gateway (only envoy-gateway-system, port 9898)
        ──> Service podinfo ──> pod
```

Plain HTTP on port 80 is answered by the `http-to-https` HTTPRoute with a 301.

## Identity path (pod to Key Vault)

1. The workload identity webhook sees `azure.workload.identity/use: "true"` on the pod and projects a service account
   token, signed by the cluster's OIDC issuer, with audience `api://AzureADTokenExchange`.
2. When the CSI volume mounts, the Azure provider for the Secrets Store CSI driver presents that token to Entra ID.
3. Entra ID checks the federated credential: issuer equals the cluster OIDC URL and subject equals
   `system:serviceaccount:podinfo:podinfo`. It then returns an access token for the managed identity.
4. The provider reads `podinfo-ui-message` from Key Vault over the private endpoint, writes it to
   `/mnt/secrets-store`, and mirrors it into the Secret `podinfo-kv`.
5. The container reads it as `PODINFO_UI_MESSAGE`, and the podinfo UI displays it.

## GitOps sync order

| Wave | Application | Why here |
|---|---|---|
| -10 | AppProjects | Everything else references them |
| -5 | `argocd` | Self-management first, so upgrades are never blocked by add-ons |
| 0 | `envoy-gateway` | Installs the Gateway API CRDs that cert-manager and the config need |
| 1 | `cert-manager`, `kyverno` | cert-manager starts with Gateway API support enabled |
| 10 | `platform-config`, `kyverno-policies` | Need the CRDs from earlier waves (`SkipDryRunOnMissingResource`) |
| 20 | `workloads` ApplicationSet | Apps arrive after ingress, TLS and policy are in place |

Inside `platform-config`, waves order the PKI chain: self-signed issuer, then the root CA certificate, then the CA
issuer, then the wildcard certificate and the Gateway, then the redirect route.

## Delivery path (CI-promoted apps)

```text
Azure Pipelines (self-hosted agent, inside the API allow-list)
  Build ─► az acr login (AcrPush) ─► docker build (tests inside) ─► Trivy ─► push ─► digest
  PrepareCluster ─► kubectl auth can-i (RBAC Writer, own namespace) ─► apply ConfigMap <app>-config
  Promote ─► git commit "image: <acr>/<app>@sha256:..." to gitops/apps/<app>/<env>/deployment.yaml
  VerifyRollout ─► wait until the Deployment shows that digest ─► kubectl rollout status
Argo CD
  apps-sandbox / apps-prod ApplicationSets ─► Application <app>-<env> (project "apps")
  kustomize: namespace.yaml + <app repo>//deploy/base?ref=vX.Y.Z + deployment.yaml (digest)
Kubernetes
  Kyverno admission (pinned image, probes, limits, hardened context) ─► rolling update (maxUnavailable 0)
  Pods pull from ACR with the kubelet identity (AcrPull)
```

Prod differs only in its trigger (main), the approval on the `orders-api-prod` Azure DevOps environment, and
`prune: false` on its ApplicationSet.

## Security controls at a glance

| Threat | Control |
|---|---|
| Stolen kubeconfig | Local accounts disabled; Entra tokens only; API server IP allow-list |
| Leaked app credential | No secrets: workload identity federation, scoped to one service account |
| Lateral movement between pods | Cilium-enforced default-deny NetworkPolicies per namespace |
| Privileged or root containers | Pod Security `restricted` + Kyverno hardened-security-context policy |
| Unrepeatable deployments | Kyverno blocks `latest` and untagged images; CI does too |
| Tampered images | Pipeline signs with cosign (Key Vault key); optional Kyverno `ImageValidatingPolicy` verifies |
| Config drift | Argo CD self-heal; Terraform plan in PRs |
| Key Vault exfiltration from the Internet | Firewall default Deny; pods use the private endpoint |
| Unpatched nodes | NodeImage OS channel and patch auto-upgrade in a weekly window |
| Untraceable admin actions | `kube-audit-admin` and `guard` logs to Log Analytics |
