# Project breakdown and interview guide

A personal project that shows how I would build and run an AKS platform. Use this page to prepare for
interviews: the pitch, the walkthrough, the likely questions and honest answers.

## 30-second pitch

> "I built an AKS platform where Terraform creates the Azure side: network, cluster, identities, Key Vault, registry
> and monitoring. Everything inside the cluster is delivered by Argo CD from Git: the Gateway API ingress, TLS with
> cert-manager, Kyverno admission policies and the apps. The cluster has no local admin account, pods get Azure access
> through workload identity with no secrets, and CI validates every layer before merge, including cross-checks between
> Terraform and the Kubernetes manifests. I can rebuild it from scratch with one apply, one bootstrap script and a wait."

## 2-minute walkthrough (follow the diagram)

1. **Boundary.** Terraform stops at the cluster. Argo CD is installed once, then manages itself and everything else.
   That avoids the "Terraform Helm provider" trap: a single state holding cluster credentials, and drift only noticed at
   the next plan.
2. **Access.** Entra ID with Azure RBAC, local accounts disabled, API server locked to my IP. No static kubeconfig exists.
3. **Network.** CNI Overlay with Cilium: pods don't consume VNet IPs, NetworkPolicy is eBPF-enforced, and each app
   namespace is default-deny.
4. **GitOps.** App-of-apps with sync waves: Gateway API CRDs first, then cert-manager and Kyverno, then config that
   needs those CRDs, then apps. Three AppProjects limit what each layer may create. An ApplicationSet turns a folder
   into an app.
5. **Ingress.** ingress-nginx is retired, so I used the Gateway API with Envoy Gateway. The platform owns the Gateway;
   app teams own HTTPRoutes and can only attach if their namespace carries the right label.
6. **Secrets.** Workload identity: the federated credential trusts exactly one service account. The CSI driver pulls
   the secret from Key Vault over a private endpoint. The demo page shows the value, which proves the whole chain.
7. **Policy.** Kyverno 1.20 CEL policies deny unpinned images, missing probes and limits, and weak security contexts.
   The same rules run in CI, so failures show up in the PR.
8. **Quality.** Ten mocked `terraform test` runs, TFLint, Checkov, kubeconform against CRD schemas, and a Python
   cross-layer validator with 38 unit tests.

## Likely questions and answers

**Why not install Argo CD and the add-ons with Terraform's Helm provider?**
The provider would need cluster credentials from a resource created in the same apply. Two lifecycles get coupled,
so a cluster replacement or an add-on upgrade becomes one risky plan. In-cluster drift is also invisible until the next
plan. With GitOps, the controller reconciles continuously and CI never needs cluster credentials.

**How do sync waves work between Applications? Doesn't Argo CD ignore child health?**
Since Argo CD 1.8 the `Application` health check was removed, so a parent doesn't wait for children by default. I
added a Lua health customization for `argoproj.io/Application` in the Argo CD values, so the root app waits for each
wave to be Healthy before moving on.

**What happens if someone runs `kubectl edit` in production?**
Self-heal reverts it within the reconciliation interval. The change is visible in the Argo CD UI and audit logs. And
because local accounts are off, the person is identifiable through Entra ID.

**Why is prune disabled on the Argo CD Application?**
A bad commit (say, a wrong values file) must not be able to delete the controller that would fix it. Everything else
prunes.

**Walk me through workload identity.**
The cluster has an OIDC issuer. The webhook projects a service account token into the pod. Entra ID has a federated
credential on a managed identity that trusts issuer = my cluster and subject = `system:serviceaccount:podinfo:podinfo`.
The token is exchanged for an Entra token, which is short-lived and scoped by RBAC to `Key Vault Secrets User` on one
vault. No secret exists anywhere.

**How do the identity IDs get into the manifests without hard-coding?**
A script reads Terraform outputs and writes an env file in the overlay. Kustomize `replacements` inject the values into
the ServiceAccount annotation and the SecretProviderClass. The generated ConfigMap is marked `local-config` so it's
never deployed.

**Why Gateway API and Envoy Gateway?**
ingress-nginx was retired upstream in March 2026. The Gateway API separates roles (platform: GatewayClass and Gateway;
app teams: routes) and has traffic splitting and header matching built in. On AKS, the managed alternative is the
app routing add-on's Gateway API mode; I chose Envoy Gateway to stay portable and to show the install end to end.

**Why overlay networking?**
Pods don't consume VNet address space, so a `/24` per node pool is enough and the VNet can be peered into a
hub-and-spoke network without IP planning pain. Cilium gives eBPF NetworkPolicy enforcement.

**Why no CPU limits in your policy?**
CPU is compressible. Limits cause CFS throttling even when the node is idle, and don't protect neighbours better
than requests do. Memory isn't compressible, so a memory limit is required.

**Why is the API server public?**
Cost and simplicity for a lab. It is locked to authorized IPs and Entra-only. Production would be a private cluster with
a runner inside the VNet; ADR 0005 covers it. GitOps doesn't change, because Argo CD runs inside the cluster.

**How would you take this to production?**
Standard tier, three zones, private cluster, NAT gateway or Azure Firewall egress, Premium ACR with a private endpoint,
Argo CD HA with Entra SSO, Kyverno with 3 replicas, image signature verification in Deny mode, Managed Prometheus and
Grafana with SLO alerts, and a second environment promoted via PR. ADR 0007 lists each change.

**How do you upgrade Kubernetes safely?**
Patch versions auto-upgrade in a weekly maintenance window, and node images update weekly. Minor upgrades are a PR
that changes `kubernetes_version`: check deprecated APIs first, then plan and apply. Surge 33% and PDBs keep apps
serving.

**What does CI actually catch?**
Formatting and provider schema errors (terraform validate), misconfigurations (tflint, checkov), invalid manifests
(kubeconform with CRD schemas), and the integration mistakes that no generic tool catches. Examples: an HTTPRoute on a
listener that doesn't exist, a namespace missing the gateway label, a workload identity without a matching
ServiceAccount, or the bootstrap script and Argo CD pinning different chart versions.

**What was hard?**
Ordering (CRDs before the resources that use them, cert-manager needing Gateway API CRDs at start-up), and keeping
environment-specific IDs out of Git while keeping the manifests declarative. Also AzureRM 5.0 breaking changes: for
example, `node_provisioning_profile` is now required on the cluster and Key Vault needs `rbac_authorization_enabled`.

**Why bring your own kubelet identity instead of letting AKS create one?**
The AKS-created kubelet identity only exists after the cluster is built, so anything that depends on it (AcrPull,
Key Vault access) has to wait, and a cluster rebuild gives you a new identity and orphaned role assignments. A
pre-created user-assigned identity has a stable principal ID. The trade-off is one extra role: the control-plane
identity needs Managed Identity Operator on the kubelet identity so AKS can attach it to the node scale sets. It also
made the mocked `terraform test` work, because the output no longer indexes into a computed block that's empty at
plan time. That came from a real CI failure, and it's a good story to tell.

**Why no `prevent_destroy` on Key Vault when TFLint asks for it?**
It's a disposable lab that has to be destroyed after each session; `prevent_destroy` would block that. The waiver is
an inline `tflint-ignore` with the reason written next to it, and purge protection still protects the vault's
contents. In a long-lived environment I'd turn it on.

**v1.1.0: how does an app team ship onto the platform?**
Through the pipeline templates. The pipeline builds and scans the image, pushes it, then commits only the image
digest into `gitops/apps/<app>/<env>/deployment.yaml`; Argo CD deploys it. The app team owns the manifests' shape
in its own repo (pulled here at a release tag), the platform owns the namespace, hostname and policy. Rollback is a
`git revert`.

**What can the pipeline's identity do in the cluster?**
Very little, on purpose: AcrPush on the registry, Cluster User (fetch a kubeconfig, no rights by itself) and
AKS RBAC Writer scoped to `/namespaces/orders-api-dev` and `/namespaces/orders-api-prod`. It writes one ConfigMap
and watches its rollout. It cannot touch another team's namespace or anything cluster-wide, and it never applies
Deployments. That's Terraform (`delivery_pipelines`), tested with mocked providers.

**Why keep app environments in the platform repo rather than a separate GitOps repo?**
Fewer moving parts for one team, and a single review point for new namespaces (the `apps` AppProject). The
trade-off is that the pipeline's Git token can write to the whole repo; with more teams I'd move `gitops/apps` to
its own repo, or protect everything else with CODEOWNERS and branch rules. ADR 0008 has the reasoning.

## Demo script (5 minutes)

1. Show `kubectl -n argocd get applications` and the Argo CD tree for `root`.
2. `curl -sk --resolve podinfo.lab.internal:443:<ip> https://podinfo.lab.internal/` shows the Key Vault message.
3. `kubectl -n default create deployment x --image=nginx:latest --dry-run=server` shows the Kyverno denial.
4. `kubectl -n podinfo scale deploy/podinfo --replicas=5`, then watch the HPA scale it back to its target (the Deployment has no replicas field, so Argo CD leaves scaling to the HPA).
5. Open a PR that bumps the image tag and show CI's checks.

## Being honest about scope

This is a personal learning project, built and tested by me in my own subscription. It is not a copy of any
employer's system. The design choices and trade-offs are mine, and the ADRs explain them.
