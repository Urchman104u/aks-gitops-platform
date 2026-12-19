# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [1.1.0] - 2026-12-19

### Added
- `gitops/apps/`: environments for services promoted by CI, starting with
  [orders-api](https://github.com/Urchman104u/orders-api) (`sandbox/dev` and `prod`). Each pulls the app's
  `deploy/base` at a release tag; the delivery pipeline maintains only the image digest.
- `apps` AppProject and the `apps-sandbox` / `apps-prod` ApplicationSets (prod without automatic pruning).
- Terraform `delivery_pipelines`: AcrPush, Cluster User and namespace-scoped AKS RBAC Writer for each pipeline
  identity; outputs `acr_name` and `delivery_namespace_grants`; 4 new `terraform test` runs (14 in total).
- `scripts/onboard-app.sh`: sets the registry in an app's environments and prints the remaining steps.
- Validator: app environment conventions, pinned remote kustomize bases, generic ApplicationSet namespace
  evaluation; 8 new unit tests (38 in total).
- ADR 0008, runbook section "Onboard a CI-delivered app", delivery path in the architecture doc.

### Changed
- The `workloads` AppProject is now described as platform-owned samples; CI-delivered services use `apps`.

## [1.0.0] - 2026-12-19

### Added
- Terraform modules `network`, `aks` and `workload-identity`, and the `dev` environment (AzureRM 5.16).
- AKS 1.36: Entra ID + Azure RBAC, local accounts disabled, API server IP allow-list, Azure CNI Overlay with Cilium,
  OIDC issuer and workload identity, Secrets Store CSI add-on, Container Insights, control plane audit logs,
  patch auto-upgrade and NodeImage OS updates in a weekly maintenance window.
- Key Vault (RBAC, purge protection, firewall, private endpoint), ACR (AcrPull for kubelet), Log Analytics with a daily cap.
- Argo CD 3.6 (chart 10.20.9) app-of-apps with sync waves, three AppProjects and self-management.
- Envoy Gateway 1.10 (Gateway API), cert-manager 1.22 lab PKI, Kyverno 1.20 CEL policies in Deny mode.
- podinfo sample workload: Kustomize base and overlay, workload identity, Key Vault secret via CSI, HPA, PDB,
  NetworkPolicies, HTTPRoute.
- CI: Terraform fmt/validate/test, TFLint, Checkov, yamllint, kustomize build, kubeconform, ShellCheck,
  cross-layer validator with 30 unit tests. OIDC `terraform plan` workflow.
- Scripts for bootstrap, environment rendering and smoke tests; ADRs, runbook, cost notes and architecture diagram.
