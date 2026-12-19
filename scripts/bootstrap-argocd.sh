#!/usr/bin/env bash
# Day-0 bootstrap: connect to the cluster, install Argo CD once with Helm,
# then hand over to GitOps by applying the root (app-of-apps) Application.
# After this, every change goes through Git - including Argo CD upgrades.
#
# Usage: ./scripts/bootstrap-argocd.sh        (ENVIRONMENT=dev by default)
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Keep in sync with gitops/root/argocd.yaml (CI fails if they differ).
ARGOCD_CHART_VERSION="10.20.9"

require az kubectl kubelogin helm terraform

resource_group="$(tf_output resource_group_name)"
cluster_name="$(tf_output cluster_name)"

log "Fetching credentials for ${cluster_name} (Entra ID auth, no local admin)"
az aks get-credentials --resource-group "$resource_group" --name "$cluster_name" --overwrite-existing
kubelogin convert-kubeconfig -l azurecli
kubectl get nodes -o wide

log "Installing Argo CD chart ${ARGOCD_CHART_VERSION}"
helm repo add argo https://argoproj.github.io/argo-helm --force-update >/dev/null
helm upgrade --install argocd argo/argo-cd \
  --version "$ARGOCD_CHART_VERSION" \
  --namespace argocd --create-namespace \
  --values "${REPO_ROOT}/gitops/bootstrap/argocd-values.yaml" \
  --wait --timeout 10m

log "Creating AppProjects and the root Application"
kubectl apply -f "${REPO_ROOT}/gitops/root/projects.yaml"
kubectl apply -f "${REPO_ROOT}/gitops/bootstrap/root-app.yaml"

log "Done. Argo CD now reconciles gitops/root from Git."
cat <<'NEXT'

Watch the rollout:
  kubectl -n argocd get applications -w

Open the UI (https://localhost:8080, user: admin):
  kubectl -n argocd port-forward svc/argocd-server 8080:443
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

Then run ./scripts/smoke-test.sh
NEXT
