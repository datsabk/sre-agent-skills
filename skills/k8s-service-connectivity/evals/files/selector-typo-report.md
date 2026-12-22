## Service connectivity

Context: `kind-sre-agent-skills` · Scope: service shop/web · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | service/shop/web | Service selector app=wbe matches no pods, so the Service has no endpoints |

### 1. Service selector app=wbe matches no pods, so the Service has no endpoints

- **Severity:** critical
- **Object:** `service/shop/web`
- **Finding id:** `svc.selector_no_match`

Evidence:

- Selector: app=wbe
- Matching pods: 0 of 4 active pod(s) in namespace shop
- No pod has app=wbe; 2 pod(s) have app=web: web-5d8f7c9b6-k2x9q, web-5d8f7c9b6-p7m4t
- EndpointSlices: 1 slice(s), 0 endpoint(s)
- Effect: kube-proxy rejects connections to a Service with no endpoints (clients see connection refused)

Next steps (read-only unless marked HUMAN-RUN):

- Did you mean app=web? Compare: kubectl get pods -n shop -l app=web
- Proposed (HUMAN-RUN): fix spec.selector of Service web in source control, or: kubectl patch service web -n shop --type=merge -p '{"spec":{"selector":{"app":"web"}}}'. Blast radius: the Service starts sending traffic to every pod the new selector matches. Rollback: re-apply the previous selector.

### Notes

- Service shop/web: type ClusterIP, clusterIP 10.96.120.15, selector app=wbe; ports: http 80/TCP -> targetPort http.
- Backends: 0 matching pod(s), 0 Ready; EndpointSlices: 1 slice(s), 0 ready endpoint(s).
- In-cluster DNS name: web.shop.svc.cluster.local (cluster.local is the default cluster domain; yours may differ).
- Cluster DNS: coredns 2/2 available.
- In-pod DNS and connection tests need exec or run, which this read-only script never uses. Proposed (HUMAN-RUN): kubectl run svc-probe -n shop --rm -i --restart=Never --image=registry.k8s.io/e2e-test-images/agnhost:2.55 --command -- sh -c 'nslookup web.shop.svc.cluster.local; /agnhost connect --timeout=3s web.shop.svc.cluster.local:80 && echo CONNECTED' (prints DNS, TIMEOUT or REFUSED on failure). Blast radius: one short-lived pod in namespace shop; quotas and Pod Security admission apply. Rollback (cleanup): --rm deletes it on exit; otherwise kubectl delete pod svc-probe -n shop --ignore-not-found.
