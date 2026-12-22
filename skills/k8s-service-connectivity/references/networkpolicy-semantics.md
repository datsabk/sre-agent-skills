# NetworkPolicy semantics used by the script

The script evaluates `networking.k8s.io/v1` NetworkPolicies in jq. The rules below were checked
against the upstream concept page (`content/en/docs/concepts/services-networking/network-policies.md`
in kubernetes/website) and the API comments in `k8s.io/api/networking/v1/types.go`.

## Isolation

- A pod is **isolated for ingress** if any NetworkPolicy in its namespace selects it
  (`spec.podSelector`, where `{}` selects every pod) and has `Ingress` in `policyTypes`.
  The same holds for egress with `Egress`.
- When `policyTypes` is omitted, the API server sets `Ingress` always and `Egress` only if the
  policy has `egress` rules. A deny-all-egress policy therefore needs `policyTypes: [Egress]`.
- A pod that no policy selects for a direction is not restricted in that direction.
- Once isolated, a connection is allowed only if **some** rule of **some** policy that selects the
  pod allows it. Policies add up; there are no deny rules and order does not matter.
- A connection needs both ends to agree: egress of the client and ingress of the backend.
- Traffic from the pod's own node is always allowed. Kubelet probes come from the node, so pods
  stay Ready while every client is blocked.

## Rules

A rule allows traffic that matches both its peers (`from` for ingress, `to` for egress) and its `ports`.

| Field | Empty or missing | Otherwise |
|---|---|---|
| `from` / `to` | All sources / destinations | Any listed peer matches (OR) |
| `ports` | All ports | Any listed port matches (OR) |
| `ingress` / `egress` list | The policy allows nothing (it only isolates) | Any rule matches (OR) |

## Peers

| Peer | Matches |
|---|---|
| `podSelector` only | Pods with those labels **in the policy's own namespace** |
| `namespaceSelector` only | **All** pods in namespaces with those labels (`{}` = every namespace) |
| Both in the same peer | Pods with those labels in those namespaces (AND) |
| Two separate peers | Either one (OR); a common YAML indentation mistake |
| `ipBlock` | IP ranges. The script cannot evaluate it without IPs and reports "may allow (ipBlock)" |

Every namespace carries the immutable label `kubernetes.io/metadata.name=<name>`, which is how a
policy selects a namespace by name.

`ipBlock` is meant for cluster-external addresses. Whether it sees the original client IP or a node
or load-balancer IP after SNAT depends on the network plugin and Service implementation.

## Ports

- `protocol` defaults to `TCP`; a rule for UDP 8080 does not allow TCP 8080.
- `port` may be a number or a **named port**; a named port matches when the destination pod has a
  container port with that name, protocol and number.
- `endPort` (numeric `port` only) makes a range, `port` to `endPort` inclusive.
- Ports are evaluated on the **backend pod port** after the Service translates the ClusterIP and
  Service port (for example Service port 80 to pod port 8080). Allow the pod port, not the Service port.

## How the script answers

Each check is yes, no or maybe. "Maybe" comes from `ipBlock` peers, unknown client labels
(`--from-labels` not given) and unknown namespace labels. The script combines them as: allowed if
the pod is not isolated, or if some applicable rule matches. A policy whose selector may or may not
select the client (unknown labels) is marked "applies only if the source pod matches ...".

## Things policies cannot express

No explicit deny, no Service names as peers, no node identities, no TLS or L7 rules, and no logging
of dropped connections in the API. Enforcement is entirely up to the network plugin: a cluster
whose plugin does not implement NetworkPolicy ignores every policy.
