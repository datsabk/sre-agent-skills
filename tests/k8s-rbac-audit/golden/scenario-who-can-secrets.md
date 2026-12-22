## RBAC who-can: get secrets

Context: `kind-sre-agent-skills` · Scope: namespace sre-rbac · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**No problems found** (informational items only).

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | info | serviceaccount/sre-rbac/deployer | ServiceAccount sre-rbac/deployer can get secrets in namespace sre-rbac |
| 2 | info | serviceaccount/sre-rbac/ghost | ServiceAccount sre-rbac/ghost can get secrets in namespace sre-rbac (the ServiceAccount does not exist yet) |
| 3 | info | serviceaccount/sre-rbac/ops | ServiceAccount sre-rbac/ops can get secrets in namespace sre-rbac |
| 4 | info | serviceaccount/sre-rbac/reader | ServiceAccount sre-rbac/reader can get secrets in namespace sre-rbac |

### 1. ServiceAccount sre-rbac/deployer can get secrets in namespace sre-rbac

- **Severity:** info
- **Object:** `serviceaccount/sre-rbac/deployer`
- **Finding id:** `rbac.who_can`

Evidence:

- ClusterRoleBinding sre-rbac-deployer-admin -> ClusterRole cluster-admin (all namespaces): * on * [*]

### 2. ServiceAccount sre-rbac/ghost can get secrets in namespace sre-rbac (the ServiceAccount does not exist yet)

- **Severity:** info
- **Object:** `serviceaccount/sre-rbac/ghost`
- **Finding id:** `rbac.who_can`

Evidence:

- RoleBinding sre-rbac/ghost -> Role secret-reader (namespace sre-rbac): get,list on secrets [core]

### 3. ServiceAccount sre-rbac/ops can get secrets in namespace sre-rbac

- **Severity:** info
- **Object:** `serviceaccount/sre-rbac/ops`
- **Finding id:** `rbac.who_can`

Evidence:

- RoleBinding sre-rbac/ops-everything -> Role everything (namespace sre-rbac): * on * [*]

### 4. ServiceAccount sre-rbac/reader can get secrets in namespace sre-rbac

- **Severity:** info
- **Object:** `serviceaccount/sre-rbac/reader`
- **Finding id:** `rbac.who_can`

Evidence:

- RoleBinding sre-rbac/reader-secret-reader -> Role secret-reader (namespace sre-rbac): get,list on secrets [core]

### Notes

- 4 subject(s) can get secrets in namespace sre-rbac, computed from 14 binding(s) without impersonation (like kubectl-who-can).
- 3 built-in subject(s) (system: users and groups, system: roles, kubeadm:cluster-admins) with this access are not listed (pass --include-system to show them).
- Group members come from the authenticator and cannot be listed from RBAC; other authorizers (Node, webhook) can allow more.
