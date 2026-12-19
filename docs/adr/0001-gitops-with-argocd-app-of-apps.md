# ADR 0001: GitOps with Argo CD app-of-apps; Terraform stops at the cluster boundary

**Status:** Accepted

## Context

Two tools could install things into the cluster: Terraform (through the Helm and Kubernetes providers) or a GitOps
controller. Using Terraform for both Azure resources and in-cluster objects is a common anti-pattern. A single
state ends up holding cluster credentials, provider configuration depends on a resource that the same apply creates,
and drift inside the cluster is only noticed on the next `terraform plan`.

## Decision

- Terraform owns Azure: network, cluster, identities, Key Vault, registry, monitoring.
- Argo CD owns everything inside the cluster. It is installed once by `scripts/bootstrap-argocd.sh`, which then applies
  a single **root Application** (app-of-apps) pointing at `gitops/root/`.
- `gitops/root/argocd.yaml` makes Argo CD **manage itself** with the same values file the bootstrap used, so upgrades
  are a pull request that changes `targetRevision`.
- **Sync waves** order the add-ons: Argo CD (-5), Envoy Gateway and Gateway API CRDs (0), cert-manager and Kyverno (1),
  CRD-dependent configuration and policies (10), workloads (20). A custom health check for `Application` makes the
  parent wait for each child to be Healthy, which is what makes waves work across Applications.
- **Three AppProjects** are the RBAC boundary. `bootstrap` can only create Argo CD objects. `platform` may create
  cluster-scoped resources in platform namespaces. `workloads` may create namespaced resources in its team namespaces
  only, and cannot touch quotas or limit ranges.
- Workloads come from an **ApplicationSet** git-directory generator: a new folder under `gitops/workloads/` becomes
  a new Application.

## Consequences

- The cluster can be rebuilt from Git: `terraform apply`, then bootstrap, then wait.
- Drift is corrected continuously (self-heal), not at the next plan.
- Argo CD only pulls from Git. CI never needs cluster credentials.
- The bootstrap is the one imperative step. CI checks that the bootstrap script and the self-managed Application
  pin the same chart version, so they cannot drift apart.
- `prune` is disabled for Argo CD's own Application: a bad commit must not be able to delete the controller.
