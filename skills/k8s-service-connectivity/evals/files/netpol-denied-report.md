## Service connectivity

Context: `kind-sre-agent-skills` · Scope: service shop/web from namespace batch pods app=report-job · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | service/shop/web | NetworkPolicy denies ingress from pods with app=report-job in batch to Service web on port 8080/TCP |

### 1. NetworkPolicy denies ingress from pods with app=report-job in batch to Service web on port 8080/TCP

- **Severity:** high
- **Object:** `service/shop/web`
- **Finding id:** `svc.netpol_denied`

Evidence:

- Source: pods with app=report-job in namespace batch (namespace labels: kubernetes.io/metadata.name=batch,role=batch)
- Destination: 2 backend pod(s) of Service web on port 8080/TCP (Service port 80)
- Backend pods are isolated for ingress by: allow-storefront, default-deny-ingress
- allow-storefront rule 1: from any pod in namespaces with role=frontend; ports http/TCP -> the source does not match
- default-deny-ingress: no ingress rules, so it allows nothing (default deny: selects every pod)
- Traffic from each pod's own node (kubelet probes) is always allowed, so pods can be Ready while clients time out

Next steps (read-only unless marked HUMAN-RUN):

- Confirm the policies and namespace labels: kubectl get networkpolicy -n shop -o yaml; kubectl get namespace batch --show-labels
- Proposed (HUMAN-RUN): add this ingress rule to a policy that selects the backends (app=web), in source control: {"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"batch"}},"podSelector":{"matchLabels":{"app":"report-job"}}}],"ports":[{"port":8080,"protocol":"TCP"}]}. Blast radius: every pod the new peer matches can connect to these pods on that port. Rollback: remove the rule.
- Reproduce from a pod with the same labels with the HUMAN-RUN probe pod in the notes; a policy drop shows as TIMEOUT.

### Notes

- Service shop/web: type ClusterIP, clusterIP 10.96.120.15, selector app=web; ports: http 80/TCP -> targetPort http.
- Backends: 2 matching pod(s), 2 Ready; EndpointSlices: 1 slice(s), 2 ready endpoint(s).
- In-cluster DNS name: web.shop.svc.cluster.local (cluster.local is the default cluster domain; yours may differ).
- Cluster DNS: coredns 2/2 available.
- NetworkPolicies take effect only if the cluster's network plugin enforces them.
- In-pod DNS and connection tests need exec or run, which this read-only script never uses. Proposed (HUMAN-RUN): kubectl run svc-probe -n batch --rm -i --restart=Never --image=registry.k8s.io/e2e-test-images/agnhost:2.55 --labels=app=report-job --command -- sh -c 'nslookup web.shop.svc.cluster.local; /agnhost connect --timeout=3s web.shop.svc.cluster.local:80 && echo CONNECTED' (prints DNS, TIMEOUT or REFUSED on failure). Blast radius: one short-lived pod in namespace batch carrying the client's labels, so any Service that selects them may route traffic to it while it runs; quotas and Pod Security admission apply. Rollback (cleanup): --rm deletes it on exit; otherwise kubectl delete pod svc-probe -n batch --ignore-not-found.
