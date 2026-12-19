# ADR 0003: Azure CNI Overlay with the Cilium data plane

**Status:** Accepted

## Context

With classic Azure CNI every pod takes a VNet IP, so subnets must be sized for pods × nodes × surge, and address
space runs out quickly in a hub-and-spoke estate. Kubenet saves IPs but uses route tables, has scale limits and is
being phased out.

## Decision

- `network_plugin = "azure"`, `network_plugin_mode = "overlay"`: pods get IPs from a private overlay range
  (`192.168.0.0/16`); only nodes use VNet IPs. The node subnets are a modest `/24`.
- `network_data_plane = "cilium"` and `network_policy = "cilium"`: an eBPF data plane, with Kubernetes
  NetworkPolicy enforced without iptables chains.
- Service CIDR `172.16.0.0/16` and overlay CIDR are chosen not to overlap the VNet (`10.40.0.0/16`) or typical
  on-premises ranges.
- `outbound_type = "loadBalancer"` for the lab. Production would use a NAT gateway or Azure Firewall
  (`userDefinedRouting`) for predictable egress IPs and egress filtering.

## Consequences

- Small VNet footprint, easy to peer later.
- Pods are not directly routable from outside the cluster. Ingress goes through the Gateway, which is the intended design.
- NetworkPolicies (default-deny plus explicit allows) are enforced by Cilium.
- Network plugin choices force a new cluster if changed, so they live in the module, not in tfvars.
