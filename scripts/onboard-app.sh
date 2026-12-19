#!/usr/bin/env bash
# Points an app's GitOps environments at this platform's container registry,
# so the delivery pipeline's Promote stage can find and rewrite the image line.
# Run once per app after `terraform apply` (and again if the registry changes).
#
# Usage: ./scripts/onboard-app.sh <app>          e.g. ./scripts/onboard-app.sh orders-api
#
# It rewrites only the registry host in gitops/apps/<app>/**/deployment.yaml,
# then prints what the app's azure-pipelines.yml and terraform.tfvars need.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

app="${1:-}"
[[ -n "$app" ]] || die "Usage: $0 <app>"
[[ "$app" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || die "App name must be a DNS label, got '${app}'"
require terraform

app_dir="${REPO_ROOT}/gitops/apps/${app}"
[[ -d "$app_dir" ]] || die "No folder ${app_dir#"${REPO_ROOT}"/}. Create its environments first (see gitops/apps/README.md)."

acr_name="$(tf_output acr_name)"
login_server="${acr_name}.azurecr.io"

mapfile -t manifests < <(find "$app_dir" -name deployment.yaml -type f | sort)
[[ ${#manifests[@]} -gt 0 ]] || die "No deployment.yaml under ${app_dir#"${REPO_ROOT}"/}"

for manifest in "${manifests[@]}"; do
  # Replace any <name>.azurecr.io host in front of /<app>, keeping tag or digest.
  sed -i -E "s#(image:[[:space:]]*)[a-z0-9]+\.azurecr\.io/${app}([:@])#\1${login_server}/${app}\2#" "$manifest"
  grep -qE "image:[[:space:]]*${login_server//./\\.}/${app}[:@]" "$manifest" \
    || die "${manifest#"${REPO_ROOT}"/} has no '<registry>.azurecr.io/${app}' image line to update"
  log "Registry set in ${manifest#"${REPO_ROOT}"/}"
done

mapfile -t namespaces < <(find "$app_dir" -name kustomization.yaml -type f -exec sed -n 's/^namespace:[[:space:]]*//p' {} + | sort)
quoted="$(printf '"%s", ' "${namespaces[@]}")"
plain="$(printf '%s, ' "${namespaces[@]}")"

cat <<NEXT

Next:
  1. Commit and push the registry change:
       git add gitops/apps/${app}
       git commit -m "chore(${app}): use registry ${acr_name}"
       git push
  2. In the app repo's azure-pipelines.yml set:
       containerRegistry: ${acr_name}
  3. Give the pipeline's identity its rights (terraform.tfvars), then terraform apply:
       delivery_pipelines = {
         ${app} = {
           principal_id = "<object ID of the service connection's service principal>"
           namespaces   = [${quoted%, }]
         }
       }
  4. Make sure the "apps" AppProject (gitops/root/projects.yaml) lists: ${plain%, }
NEXT
