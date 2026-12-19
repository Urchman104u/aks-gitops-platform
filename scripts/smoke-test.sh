#!/usr/bin/env bash
# End-to-end checks after bootstrap:
#   1. every Argo CD Application is Synced and Healthy
#   2. the Gateway has a public IP and HTTP redirects to HTTPS
#   3. podinfo answers over HTTPS and shows the message from Key Vault
#   4. Kyverno rejects a non-compliant Deployment (server-side dry run)
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require kubectl curl
host="podinfo.lab.internal"
failures=0

check() {
  local description="$1"
  shift
  if "$@"; then
    printf '  \033[32mPASS\033[0m %s\n' "$description"
  else
    printf '  \033[31mFAIL\033[0m %s\n' "$description"
    failures=$((failures + 1))
  fi
}

log "Argo CD applications"
kubectl -n argocd get applications \
  -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status'

apps_not_ready() {
  kubectl -n argocd get applications \
    -o jsonpath='{range .items[*]}{.status.sync.status}{"/"}{.status.health.status}{"\n"}{end}' |
    grep -cv '^Synced/Healthy$' || true
}
check "all applications Synced/Healthy" test "$(apps_not_ready)" -eq 0

log "Waiting for the Gateway address"
gateway_ip=""
for _ in $(seq 1 30); do
  gateway_ip="$(kubectl -n gateway-system get gateway public -o jsonpath='{.status.addresses[0].value}' 2>/dev/null || true)"
  [[ -n "$gateway_ip" ]] && break
  sleep 10
done
check "gateway has a public address (${gateway_ip:-none})" test -n "$gateway_ip"

if [[ -n "$gateway_ip" ]]; then
  redirect_code="$(curl -s -o /dev/null -w '%{http_code}' --resolve "${host}:80:${gateway_ip}" "http://${host}/")"
  check "HTTP redirects to HTTPS (got ${redirect_code})" test "$redirect_code" = "301"

  # -k: the lab CA is self-signed. To trust it instead:
  #   kubectl -n cert-manager get secret lab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > lab-ca.crt
  body="$(curl -sk --resolve "${host}:443:${gateway_ip}" "https://${host}/" || true)"
  check "podinfo answers over HTTPS" grep -q '"hostname"' <<<"$body"
  check "message comes from Key Vault" grep -q 'Key Vault' <<<"$body"
fi

log "Policy enforcement (server-side dry run, nothing is created)"
denied() {
  ! kubectl -n default create deployment smoke-latest --image=nginx:latest --dry-run=server >/dev/null 2>&1
}
check "Kyverno denies an unpinned, unhardened Deployment" denied

log "Workload identity"
check "Key Vault secret mirrored into podinfo/podinfo-kv" kubectl -n podinfo get secret podinfo-kv

echo
if ((failures > 0)); then
  die "${failures} check(s) failed. See docs/RUNBOOK.md#troubleshooting"
fi
log "All checks passed."
