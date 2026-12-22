# Testing from inside the cluster

The script reads the API only. Proving that a packet gets through needs a pod in the cluster,
which means `kubectl run`, `exec` or `debug`. Those change state, so the agent proposes them and the
user runs them.

## Probe pod

`registry.k8s.io/e2e-test-images/agnhost` is the upstream test image (the Kubernetes DNS debugging
guide uses it). It ships `nslookup`, `dig`, `curl`, `nc` and `agnhost connect`.

```bash
# HUMAN-RUN: probe from the client's namespace with the client's labels
kubectl run svc-probe -n <client-namespace> --rm -i --restart=Never \
  --image=registry.k8s.io/e2e-test-images/agnhost:2.55 --labels=<k=v,...> \
  --command -- sh -c 'nslookup <service>.<namespace>.svc.cluster.local; /agnhost connect --timeout=3s <service>.<namespace>.svc.cluster.local:<port> && echo CONNECTED'
```

Blast radius: one short-lived pod. Because it carries the client's labels, the same NetworkPolicies
apply to it, and any Service that selects those labels may send it traffic while it runs. It counts
against ResourceQuota and must pass Pod Security admission (a `restricted` namespace may reject it).
Rollback: `kubectl delete pod svc-probe -n <client-namespace> --ignore-not-found` if the session was
interrupted before `--rm` removed it.

For HTTP, replace the connect step with `curl -sS -m 3 -o /dev/null -w '%{http_code}\n' http://<service>.<namespace>.svc.cluster.local:<port>/`.
Where Docker Hub is reachable, `nicolaka/netshoot` offers more tools. Avoid `kubectl debug` into a
backend pod for this: an ephemeral container cannot be removed again without recreating the pod.

## Reading the result

| `agnhost connect` output | Likely cause | Finding to look for |
|---|---|---|
| `DNS: ...` | Name typo or wrong namespace, CoreDNS down, egress blocks port 53, headless Service without Ready pods | `svc.dns_unavailable`, `svc.netpol_egress_blocks_dns`, `svc.headless_no_ready_endpoints` |
| `REFUSED` | No ready endpoint for that Service port (kube-proxy rejects), or nothing listens on the targetPort | `svc.selector_no_match`, `svc.no_ready_backends`, `svc.target_port_unresolved`, `svc.port_not_found` |
| `TIMEOUT` | A NetworkPolicy drop, or a `Local` traffic policy on a node without an endpoint | `svc.netpol_denied`, `svc.netpol_egress_denied`, `svc.internal_traffic_local` |
| `CONNECTED` but the app fails | The network path works; look at the application, Host header or TLS name | `svc.external_name` for ExternalName |

kube-proxy installs a REJECT rule for a Service port with no endpoints and a DROP rule when a
`Local` traffic policy has no local endpoint (`pkg/proxy/iptables/proxier.go`), which is why the
two failures look different to the client.

## Other read-only checks

```bash
kubectl get endpointslices -n <namespace> -l kubernetes.io/service-name=<service> -o wide
kubectl describe service <service> -n <namespace>
kubectl get events -n <namespace> --field-selector involvedObject.name=<service>
kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=50
```
