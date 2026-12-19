# ADR 0008: CI-promoted apps live in this repo, with least-privilege pipeline identities

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

`orders-api` is built and promoted by the shared Azure Pipelines template, whose Promote stage commits an
image digest to `<root>/<service>/<prod | sandbox/<branch>>/deployment.yaml` in a GitOps repository, and whose
PrepareCluster and VerifyRollout stages use `kubectl` against the cluster.

Decisions needed: where those environment folders live, how the app's manifests and the promoted digest are
owned, and what the pipeline identity may do.

## Decision

1. **Environment folders live in this repo**, under `gitops/apps/` (separate from hand-edited
   `gitops/workloads/`). The template's `gitOpsManifestRoot` is `gitops/apps`.
2. **Each environment pulls the app's `deploy/base` from the app repo at a release tag** (kustomize remote
   base, `?ref=vX.Y.Z`), and adds only the namespace, hostname, replica floor and the image digest.
3. **Two ApplicationSets** (`apps-sandbox`, `apps-prod`) map `sandbox/<branch>` to `<service>-<branch>` and
   `prod` to `<service>-prod`, the same names the template computes. Prod does not prune automatically.
4. **A dedicated `apps` AppProject** lists each namespace explicitly. Adding one is the platform team's approval.
5. **Pipeline identities get AcrPush, Cluster User, and AKS RBAC Writer scoped to their own namespaces**
   (`delivery_pipelines` in Terraform). The pipeline never applies Deployments; Argo CD does.

## Alternatives considered

- **A separate GitOps repo for app environments.** Cleaner write isolation (the pipeline token cannot touch
  platform folders). Rejected for this lab: one more repo to wire, and the same isolation is achievable here
  with branch protection plus CODEOWNERS on everything outside `gitops/apps/`. It is the first thing I would
  change for more than a handful of teams.
- **Environment folders in the app repo.** Simple, but then CI commits to the repo that triggers CI, and the
  platform team has no review point for new namespaces. Argo CD's own guidance is to keep config separate from
  source.
- **Full manifests copied per environment.** No remote fetch, but every probe or limit change must be copied
  into each environment by hand, and drift between them goes unnoticed.
- **Pipeline runs `kubectl apply`.** Needs far broader RBAC, bypasses drift correction and leaves no Git history
  of what ran where.

## Consequences

- Rollback is `git revert` of the Promote commit.
- A manifest change in the app repo reaches an environment only when its `?ref=` is bumped here: an explicit,
  reviewable promotion of configuration, separate from image promotion.
- Argo CD's repo server needs outbound access to GitHub to fetch the remote base (it already has it).
- The validator enforces the conventions: namespace naming, pinned remote bases, a promotable image line,
  and project approval for every generated namespace.
- Until the first pipeline run, the placeholder `:bootstrap` tag leaves the pods in `ImagePullBackOff`.
