## Service connectivity

Context: `kind-sre-agent-skills` · Scope: service shop/web · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | service/shop/web | targetPort "metrics" is not a port name on any backend pod, so Service port 80 has no endpoints |

### 1. targetPort "metrics" is not a port name on any backend pod, so Service port 80 has no endpoints

- **Severity:** critical
- **Object:** `service/shop/web`
- **Finding id:** `svc.target_port_unresolved`

Evidence:

- Service port: http 80/TCP -> targetPort metrics
- Backend containers declare: http 8080/TCP
- Pods without a container port named metrics/TCP: 2 of 2 (web-5d8f7c9b6-k2x9q, web-5d8f7c9b6-p7m4t)
- EndpointSlice endpoints listing port http: 0
- EndpointSlice web-m4t7x: 2 endpoint(s) and no port http (the controller could not resolve the targetPort)
- Effect: kube-proxy rejects connections to a Service port with no endpoints (clients see connection refused)

Next steps (read-only unless marked HUMAN-RUN):

- Point targetPort at a port the containers declare (http 8080/TCP), or name a container port "metrics".
- Proposed (HUMAN-RUN): kubectl patch service web -n shop --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":"http"}]' (or fix it in source control). Blast radius: traffic on Service port 80 goes to that pod port at once. Rollback: patch targetPort back to "metrics".

### Notes

- Service shop/web: type ClusterIP, clusterIP 10.96.120.15, selector app=web; ports: http 80/TCP -> targetPort metrics.
- Backends: 2 matching pod(s), 2 Ready; EndpointSlices: 1 slice(s), 2 ready endpoint(s).
- In-cluster DNS name: web.shop.svc.cluster.local (cluster.local is the default cluster domain; yours may differ).
- Cluster DNS: coredns 2/2 available.
- No NetworkPolicies in shop: ingress to the backends is not restricted by policy.
- In-pod DNS and connection tests need exec or run, which this read-only script never uses. Proposed (HUMAN-RUN): kubectl run svc-probe -n shop --rm -i --restart=Never --image=registry.k8s.io/e2e-test-images/agnhost:2.55 --command -- sh -c 'nslookup web.shop.svc.cluster.local; /agnhost connect --timeout=3s web.shop.svc.cluster.local:80 && echo CONNECTED' (prints DNS, TIMEOUT or REFUSED on failure). Blast radius: one short-lived pod in namespace shop; quotas and Pod Security admission apply. Rollback (cleanup): --rm deletes it on exit; otherwise kubectl delete pod svc-probe -n shop --ignore-not-found.
