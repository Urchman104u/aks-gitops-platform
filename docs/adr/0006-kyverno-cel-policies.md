# ADR 0006: Kyverno CEL policies in Deny mode, platform namespaces excluded

**Status:** Accepted

## Context

Pod Security Admission (`restricted`) blocks dangerous pod settings but says nothing about operational hygiene:
mutable image tags, missing probes or missing resource requests. These cause real incidents (unrepeatable rollbacks,
traffic to unready pods, noisy neighbours). Kyverno 1.20 made the **CEL-based policy types** (`ValidatingPolicy`,
`ImageValidatingPolicy`, `policies.kyverno.io/v1`) the only engine. The legacy `ClusterPolicy` no longer executes.

## Decision

- Four `ValidatingPolicy` objects in **Deny** mode, evaluated on Deployments, StatefulSets and DaemonSets so the error
  appears on the object the developer applied, not on a ReplicaSet:
  1. `disallow-mutable-image-tags`: explicit tag (not `latest`) or digest
  2. `require-resources`: CPU and memory requests plus a memory limit (CPU limits deliberately not required)
  3. `require-probes`: readiness and liveness
  4. `require-hardened-security-context`: non-root, read-only root FS, no privilege escalation, drop ALL
- Platform namespaces (`kube-system`, `argocd`, `cert-manager`, `envoy-gateway-system`, `gateway-system`, `kyverno`)
  are excluded with a `namespaceSelector`. Third-party charts are the platform team's responsibility, and blocking them
  could break the cluster.
- The same rules run in CI (`tests/validate_repo.py`) so violations fail the pull request, not the sync.
- `optional/verify-image-signatures.yaml` is an `ImageValidatingPolicy` that checks cosign signatures made by the
  pipeline's Key Vault key. It ships in Audit mode and is not enabled by default, because it needs the public key and
  registry credentials for Kyverno.
- The chart sets `admissions.enforcer/disabled` on Kyverno's webhooks, so AKS's Admissions Enforcer does not rewrite them.

## Consequences

- Developers get a clear, specific error at apply time.
- The Azure Policy add-on is off by default (`azure_policy_enabled = false`) to avoid two admission engines in a lab.
  In an enterprise it would enforce estate-wide guardrails, while Kyverno handles workload rules owned by the platform team.
