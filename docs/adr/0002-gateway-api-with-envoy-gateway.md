# ADR 0002: Gateway API with Envoy Gateway instead of ingress-nginx

**Status:** Accepted

## Context

Kubernetes SIG Network retired the ingress-nginx project; upstream maintenance ended in March 2026, and Microsoft's
security patches for the NGINX-based AKS application routing add-on ran through November 2026. A new platform
should not start on it. The Ingress API also mixes platform concerns (load balancer, TLS) with application concerns
(paths, backends) in one object, and relies on vendor annotations for anything non-trivial.

## Decision

- Use the **Kubernetes Gateway API** (`gateway.networking.k8s.io/v1`), implemented by **Envoy Gateway**, deployed by
  Argo CD from its OCI Helm chart.
- The platform team owns one shared `Gateway` (`gateway-system/public`) with an HTTP listener and an HTTPS listener
  for `*.lab.internal`.
- The HTTP listener accepts routes **only from its own namespace**, where a single HTTPRoute redirects everything to
  HTTPS with a 301.
- The HTTPS listener accepts routes **only from namespaces labelled** `platform.io/gateway-access: "true"`. Application
  teams attach `HTTPRoute`s from their own namespace and cannot change listeners, certificates or the load balancer.

## Alternatives considered

| Option | Why not (for this project) |
|---|---|
| AKS application routing add-on, Gateway API mode (meshless Istio) | A good managed choice on AKS. Envoy Gateway was picked to stay portable across clouds and to show the Gateway API install end to end. |
| Application Gateway for Containers | Azure-managed L7 with a WAF option, but extra cost and Azure-specific resources for a lab. |
| Keep ingress-nginx | Retired upstream. |

## Consequences

- Role separation is built into the API, not into conventions.
- Traffic splitting and header matching are standard fields, not annotations.
- CI checks that every HTTPRoute references a real listener, that its hostname matches the listener's, and that its
  namespace carries the label the listener requires.
