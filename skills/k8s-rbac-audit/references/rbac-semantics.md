# RBAC semantics used by the audit

Sources: the Kubernetes RBAC documentation (`docs/reference/access-authn-authz/rbac.md`),
`user-impersonation.md` and `kubelet-authn-authz.md`, and the upstream rule evaluation code
(`pkg/apis/rbac/v1/evaluation_helpers.go`, `pkg/registry/rbac/validation/rule.go`,
`pkg/registry/rbac/escalation_check.go`).

## How a rule matches a request

A rule allows a request when its verb, API group and resource all match, and
`resourceNames` (if set) contains the object name.

| Field | Matches |
|---|---|
| `verbs` | the exact verb, or `*` |
| `apiGroups` | the exact group (`""` is the core group), or `*` |
| `resources` | the exact `resource` or `resource/subresource`, `*` (everything, subresources included), or `*/subresource` (that subresource of any resource) |
| `resourceNames` | empty means every name; otherwise the exact name |

- `pods/*` is **not** a wildcard: it matches only a resource literally named `pods/*`. Use `*/exec` or list the subresources.
- `resourceNames` cannot restrict top-level `create` (the name is not known yet) or `deletecollection`. It can restrict subresources such as `pods/exec`.
- `list` and `watch` limited by `resourceNames` work only when the client sends a `metadata.name` field selector.
- Rules are additive; there are no deny rules.

## Where a binding applies

| Binding | Role it can reference | Grants |
|---|---|---|
| ClusterRoleBinding | ClusterRole | Every namespace, plus cluster-scoped resources (nodes, PVs, ClusterRoles, ...) |
| RoleBinding | Role in the same namespace, or a ClusterRole | Namespaced resources in the binding's namespace only |

- A RoleBinding that references a ClusterRole with rules for nodes or other cluster-scoped resources grants nothing for them.
- A ServiceAccount subject without `namespace` in a RoleBinding means the binding's namespace.
- A User subject named `system:serviceaccount:<ns>:<name>` is that ServiceAccount.
- ServiceAccounts are also members of `system:serviceaccounts`, `system:serviceaccounts:<namespace>` and `system:authenticated`; the audit counts grants to the first two when it checks pods that mount tokens.
- `roleRef` is immutable; changing the role means deleting and re-creating the binding.

## Aggregated ClusterRoles

`admin`, `edit`, `view` and any ClusterRole with an `aggregationRule` get their `rules`
filled in by a controller from the ClusterRoles that match the label selectors. The audit
uses `rules` as stored; only when an aggregated role has no rules (for example in a
hand-made manifest) does it resolve them from the selectors itself, and it says so in the notes.

## Built-in roles worth knowing

| ClusterRole | Notable grants |
|---|---|
| `cluster-admin` | `*` on everything, including non-resource URLs |
| `admin` | everything in `edit`, plus Roles and RoleBindings in the namespace |
| `edit` | read Secrets, `create pods/exec` and `pods/attach`, `create serviceaccounts/token`, `impersonate serviceaccounts`, create workloads: it can act as any ServiceAccount in the namespace |
| `view` | read most objects, but not Secrets, Roles or RoleBindings |
| `system:basic-user`, `system:discovery`, `system:public-info-viewer` | self-reviews and discovery/health URLs for `system:authenticated` (and the last for `system:unauthenticated`); expected |

The API server restores the default roles and bindings at startup
(`rbac.authorization.kubernetes.io/autoupdate: "true"`), so edits to them do not last.

## Escalation paths

| Permission | Why it escalates |
|---|---|
| `escalate` on roles/clusterroles | create or edit a role with permissions the subject does not hold |
| `bind` on roles/clusterroles | bind a role the subject does not hold; a RoleBinding can grant `bind` on ClusterRoles for use in its namespace |
| `impersonate` on users, groups, serviceaccounts, uids | act as another identity with all of its access |
| `create serviceaccounts/token` | mint a token for any ServiceAccount in scope |
| `create pods/exec`, `pods/attach` | run commands in pods and read their mounted tokens |
| `get pods/exec`, `pods/attach` | the same over WebSockets on API servers that do not require `create` for the upgrade (`AuthorizePodWebsocketUpgradeCreatePermission`, beta and on by default since 1.35) |
| any verb on `nodes/proxy` | the kubelet API, whose WebSocket endpoints (authorized as `get`) allow exec in any container on the node |
| create pods or workloads in a namespace | run a pod as any ServiceAccount there (kube-system has highly privileged ones) |
| read Secrets | legacy ServiceAccount token Secrets and application credentials |

Newer clusters can also enable constrained impersonation (`impersonate:user-info`,
`impersonate:serviceaccount`, `impersonate-on:...` verbs); review those rules by hand.

## What RBAC objects cannot tell you

- Members of groups: they come from the authenticator (certificates, OIDC, webhook).
- Access granted by other authorizers (Node, webhook, ABAC) or by `system:masters` certificates.
- Which permissions are actually used: check the API server audit log before removing access.
