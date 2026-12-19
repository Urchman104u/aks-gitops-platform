#!/usr/bin/env bash
# Writes gitops/workloads/<app>/overlays/<env>/azure.env from Terraform
# outputs, so the ServiceAccount and SecretProviderClass point at the right
# managed identity and Key Vault. Commit and push the file afterwards.
#
# Usage: ./scripts/render-workload-env.sh [app]     (default app: podinfo)
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

app="${1:-podinfo}"
require terraform jq

overlay_dir="${REPO_ROOT}/gitops/workloads/${app}/overlays/${ENVIRONMENT}"
[[ -d "$overlay_dir" ]] || die "No overlay at ${overlay_dir}"

client_id="$(terraform -chdir="$TF_DIR" output -json workload_identity_client_ids | jq -r --arg app "$app" '.[$app] // empty')"
[[ -n "$client_id" ]] || die "No workload identity named '${app}'. Add it to var.workloads and apply."

key_vault_name="$(tf_output key_vault_name)"
tenant_id="$(tf_output tenant_id)"

cat >"${overlay_dir}/azure.env" <<ENV
WORKLOAD_CLIENT_ID=${client_id}
KEY_VAULT_NAME=${key_vault_name}
TENANT_ID=${tenant_id}
ENV

log "Wrote ${overlay_dir#"${REPO_ROOT}"/}/azure.env"
cat <<NEXT

Next:
  1. Create the demo secret the app reads from Key Vault:
       az keyvault secret set --vault-name ${key_vault_name} \\
         --name podinfo-ui-message --value "Hello from Key Vault via Workload Identity"
  2. Commit and push:
       git add gitops/workloads/${app}/overlays/${ENVIRONMENT}/azure.env
       git commit -m "chore(${app}): point ${ENVIRONMENT} at its workload identity"
       git push
NEXT
