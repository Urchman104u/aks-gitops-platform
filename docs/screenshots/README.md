# Screenshots

Evidence from a real deployment. Hide subscription IDs, tenant IDs, public IPs and e-mail addresses before committing.

| # | File | What to capture |
|---|---|---|
| 1 | `01-terraform-apply.png` | End of `terraform apply`: "Apply complete! Resources: N added" |
| 2 | `02-azure-resource-group.png` | Portal: `rg-aksplat-dev` resource list |
| 3 | `03-aks-overview.png` | Portal: AKS overview showing Kubernetes version, Entra ID + Azure RBAC, network: Azure CNI Overlay / Cilium |
| 4 | `04-argocd-applications.png` | Argo CD UI: all Applications Synced / Healthy |
| 5 | `05-argocd-tree.png` | Argo CD UI: the `root` app-of-apps tree |
| 6 | `06-podinfo-https.png` | Browser (hosts-file entry) or `curl` output: podinfo showing "Hello from Key Vault via Workload Identity" |
| 7 | `07-kyverno-deny.png` | Terminal: `kubectl create deployment ... nginx:latest --dry-run=server` rejected by Kyverno |
| 8 | `08-smoke-test.png` | Terminal: `./scripts/smoke-test.sh` with all checks PASS |
| 9 | `09-terraform-destroy.png` | End of `terraform destroy`: "Destroy complete!" |

To open podinfo in a browser, add `<gateway-ip> podinfo.lab.internal` to your hosts file
(`C:\Windows\System32\drivers\etc\hosts` on Windows) and accept the lab CA warning.
