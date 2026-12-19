# Cost

Approximate pay-as-you-go prices for West Europe at the time of writing. Check the
[Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/) for your region and currency.

| Item | Default layout (2 pools) | Single-pool lab (`dedicated_system_pool = false`) |
|---|---|---|
| AKS control plane (Free tier) | US$0 | US$0 |
| Nodes, `Standard_D2s_v5` at about US$0.096/hour each | 2 nodes | 1 node |
| Standard Load Balancer + public IP | about US$0.03/hour | about US$0.03/hour |
| Key Vault private endpoint | about US$0.01/hour | about US$0.01/hour |
| ACR Basic | about US$5/month | about US$5/month |
| Key Vault operations, private DNS | cents | cents |
| Log Analytics ingestion | capped at 1 GB/day | capped at 1 GB/day |
| **Approximate total, excluding logs** | **about US$0.24/hour** (about US$0.96 for a 4-hour session) | **about US$0.14/hour** (about US$0.57 for 4 hours) |

Log ingestion can add up to about US$0.12/hour in the worst case, which the 1 GB/day cap bounds.

## Guard rails

- `log_daily_quota_gb = 1` stops runaway logging.
- The autoscaler `max_count = 3` per pool caps node spend.
- Everything is in two resource groups, so `terraform destroy` removes it all. The Key Vault stays soft-deleted
  for 7 days at no cost, and the random name suffix means a new deployment never clashes with it.
- Set a budget alert on the subscription (Cost Management, then Budgets) before the first deployment.

## Free trial and quota notes

Free-trial subscriptions often have a 4 vCPU regional quota. The default layout needs 4 vCPUs plus one surge node
during upgrades. Use `dedicated_system_pool = false` (2 vCPUs) or request a quota increase.
