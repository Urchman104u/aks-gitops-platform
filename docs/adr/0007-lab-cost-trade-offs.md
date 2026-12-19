# ADR 0007: Lab cost trade-offs and what production changes

**Status:** Accepted

The defaults favour low cost and easy teardown, while keeping the production shape visible.

| Setting | Lab default | Production | Why the lab default is acceptable |
|---|---|---|---|
| AKS tier | Free | Standard (SLA) or Premium (LTS) | No SLA needed for a lab |
| Node pools | system + user, 1-3 nodes each, `Standard_D2s_v5` | Larger sizes, zones `1,2,3`, min 3 system nodes | `dedicated_system_pool = false` collapses to one node for a 4 vCPU quota |
| Zones | none | `["1","2","3"]` | Works in every region and SKU |
| API server | public + IP allow-list | private cluster | See ADR 0005 |
| Egress | Load balancer SNAT | NAT gateway or Azure Firewall (UDR) | Firewall costs more than the whole lab |
| ACR | Basic, public | Premium, private endpoint, geo-replication | Premium features are not needed for one image |
| Log Analytics | 30 days, 1 GB/day cap | Retention by policy, no hard cap, alerts | The cap prevents surprise bills |
| Kyverno | 1 admission replica | 3 replicas, PDB | Fits a small node pool |
| Argo CD | non-HA, port-forward only | HA (Redis HA), SSO, ingress with auth | Smaller footprint |
| TLS | lab CA, `*.lab.internal` | Let's Encrypt or an enterprise CA, real DNS | No domain needed to demo HTTPS |

Every one of these is a variable or a single values change. Checkov skips that follow from these choices are listed
with reasons in `.checkov.yaml`.
