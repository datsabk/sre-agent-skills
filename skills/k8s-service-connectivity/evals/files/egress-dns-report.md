## Service connectivity

Context: `kind-sre-agent-skills` · Scope: service shop/web from namespace storefront pods app=storefront-ui · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | service/shop/web | Egress NetworkPolicy in storefront blocks DNS (UDP 53 to CoreDNS), so the client cannot resolve web.shop.svc.cluster.local |
| 2 | info | service/shop/web | No NetworkPolicy isolates the backends for ingress: pods with app=storefront-ui in storefront may connect on port 8080/TCP |

### 1. Egress NetworkPolicy in storefront blocks DNS (UDP 53 to CoreDNS), so the client cannot resolve web.shop.svc.cluster.local

- **Severity:** high
- **Object:** `service/shop/web`
- **Finding id:** `svc.netpol_egress_blocks_dns`

Evidence:

- Source: pods with app=storefront-ui in namespace storefront
- Source pods are isolated for egress by: default-deny-egress, allow-web-egress
- default-deny-egress: no egress rules, so it allows nothing (default deny: selects every pod)
- allow-web-egress rule 1: to pods with app=web in namespaces with kubernetes.io/metadata.name=shop; ports 8080/TCP -> neither the destination nor the port matches
- CoreDNS pods: k8s-app=kube-dns in namespace kube-system
- Effect: lookups time out before any connection is attempted, which looks like a connectivity failure

Next steps (read-only unless marked HUMAN-RUN):

- Proposed (HUMAN-RUN): add this egress rule to a policy that selects the client, in source control: {"to":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"kube-system"}},"podSelector":{"matchLabels":{"k8s-app":"kube-dns"}}}],"ports":[{"port":53,"protocol":"UDP"},{"port":53,"protocol":"TCP"}]}. Blast radius: the selected pods can query cluster DNS. Rollback: remove the rule.

### 2. No NetworkPolicy isolates the backends for ingress: pods with app=storefront-ui in storefront may connect on port 8080/TCP

- **Severity:** info
- **Object:** `service/shop/web`
- **Finding id:** `svc.netpol_allowed`

Evidence:

- Source: pods with app=storefront-ui in namespace storefront (namespace labels: kubernetes.io/metadata.name=storefront,role=frontend)
- Destination: 2 backend pod(s) of Service web on port 8080/TCP (Service port 80)

Next steps (read-only unless marked HUMAN-RUN):

- Ingress policy is not the blocker; check the other findings, egress policies on the client and DNS.

### Notes

- Service shop/web: type ClusterIP, clusterIP 10.96.120.15, selector app=web; ports: http 80/TCP -> targetPort http.
- Backends: 2 matching pod(s), 2 Ready; EndpointSlices: 1 slice(s), 2 ready endpoint(s).
- In-cluster DNS name: web.shop.svc.cluster.local (cluster.local is the default cluster domain; yours may differ).
- Cluster DNS: coredns 2/2 available.
- No NetworkPolicies in shop: ingress to the backends is not restricted by policy.
- NetworkPolicies take effect only if the cluster's network plugin enforces them.
- In-pod DNS and connection tests need exec or run, which this read-only script never uses. Proposed (HUMAN-RUN): kubectl run svc-probe -n storefront --rm -i --restart=Never --image=registry.k8s.io/e2e-test-images/agnhost:2.55 --labels=app=storefront-ui --command -- sh -c 'nslookup web.shop.svc.cluster.local; /agnhost connect --timeout=3s web.shop.svc.cluster.local:80 && echo CONNECTED' (prints DNS, TIMEOUT or REFUSED on failure). Blast radius: one short-lived pod in namespace storefront carrying the client's labels, so any Service that selects them may route traffic to it while it runs; quotas and Pod Security admission apply. Rollback (cleanup): --rm deletes it on exit; otherwise kubectl delete pod svc-probe -n storefront --ignore-not-found.
