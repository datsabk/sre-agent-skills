## RBAC audit

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**9 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | deployment/shop/web | Pods of Deployment shop/web mount the API token of ServiceAccount shop/default, which has high RBAC findings |
| 2 | high | serviceaccount/shop/default | ServiceAccount shop/default holds privilege-escalation verbs (impersonate) in namespace shop |
| 3 | high | serviceaccount/shop/default | ServiceAccount shop/default can exec into or attach to pods in namespace shop |
| 4 | high | serviceaccount/shop/default | ServiceAccount shop/default can create tokens for ServiceAccounts in namespace shop |
| 5 | medium | serviceaccount/shop/default | The default ServiceAccount of namespace shop has RBAC bindings, which every pod without its own serviceAccountName inherits |
| 6 | medium | serviceaccount/shop/default | ServiceAccount shop/default can read Secrets in namespace shop |
| 7 | medium | user/dev@example.com | User dev@example.com can exec into or attach to pods in namespace shop |
| 8 | low | rolebinding/shop/legacy-reader | RoleBinding shop/legacy-reader references Role legacy-reader, which does not exist |
| 9 | low | serviceaccount/shop/checkout | ServiceAccount shop/checkout can read Secrets in namespace shop (only named Secrets) |

### 1. Pods of Deployment shop/web mount the API token of ServiceAccount shop/default, which has high RBAC findings

- **Severity:** high
- **Object:** `deployment/shop/web`
- **Finding id:** `rbac.pod_privileged_token`

Evidence:

- Pods: web-6b7c8d9e0f-a1b2c (Running)
- API token mounted from projected volume kube-api-access-w1x2y
- rbac.escalation_verbs (high): ServiceAccount shop/default holds privilege-escalation verbs (impersonate) in namespace shop
- rbac.pod_exec (high): ServiceAccount shop/default can exec into or attach to pods in namespace shop
- rbac.token_create (high): ServiceAccount shop/default can create tokens for ServiceAccounts in namespace shop

Next steps (read-only unless marked HUMAN-RUN):

- Any process in these pods, including an attacker after a remote-code-execution bug, can read the token at /var/run/secrets/kubernetes.io/serviceaccount/token and call the API as ServiceAccount shop/default.
- If the application never calls the Kubernetes API, it does not need the token.
- Proposed (HUMAN-RUN): set automountServiceAccountToken: false in the pod template (or give the workload a dedicated ServiceAccount with only the rules it uses) and roll it out from source control. Blast radius: the pods restart, and API calls from them fail with 401 if the application did use the token. Rollback: revert the manifest change (for a Deployment: kubectl rollout undo).

### 2. ServiceAccount shop/default holds privilege-escalation verbs (impersonate) in namespace shop

- **Severity:** high
- **Object:** `serviceaccount/shop/default`
- **Finding id:** `rbac.escalation_verbs`

Evidence:

- RoleBinding shop/default-edit -> ClusterRole edit (namespace shop): impersonate serviceaccounts
- Running pods using it: cleanup-29012345-r7t5k, web-6b7c8d9e0f-a1b2c

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding default-edit -n shop -o yaml; kubectl get clusterrole edit -o yaml
- escalate lets a subject create or edit roles with permissions it does not hold, bind lets it bind roles it does not hold, and impersonate lets it act as another user, group or ServiceAccount.
- Keep these verbs for RBAC administrators; a controller that must bind roles should name them with resourceNames.
- ClusterRole edit is a built-in default role that the API server restores at startup, so do not edit it. Proposed (HUMAN-RUN): bind a narrower custom role instead and delete RoleBinding shop/default-edit. Blast radius: ServiceAccount shop/default can no longer grant or assume permissions beyond its own. Rollback: save the object first (kubectl get rolebinding default-edit -n shop -o yaml > backup.yaml) and re-apply that file.

### 3. ServiceAccount shop/default can exec into or attach to pods in namespace shop

- **Severity:** high
- **Object:** `serviceaccount/shop/default`
- **Finding id:** `rbac.pod_exec`

Evidence:

- RoleBinding shop/default-edit -> ClusterRole edit (namespace shop): pods/attach (create, get), pods/exec (create, get)
- Running pods using it: cleanup-29012345-r7t5k, web-6b7c8d9e0f-a1b2c

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding default-edit -n shop -o yaml; kubectl get clusterrole edit -o yaml
- exec and attach run commands inside the pods in scope, so the subject can read their files, environment and mounted ServiceAccount tokens.
- ClusterRole edit is a built-in default role that the API server restores at startup, so do not edit it. Proposed (HUMAN-RUN): bind a narrower custom role instead and delete RoleBinding shop/default-edit. Blast radius: kubectl exec and attach by ServiceAccount shop/default fail with 403. Rollback: save the object first (kubectl get rolebinding default-edit -n shop -o yaml > backup.yaml) and re-apply that file.

### 4. ServiceAccount shop/default can create tokens for ServiceAccounts in namespace shop

- **Severity:** high
- **Object:** `serviceaccount/shop/default`
- **Finding id:** `rbac.token_create`

Evidence:

- RoleBinding shop/default-edit -> ClusterRole edit (namespace shop): create serviceaccounts/token
- Running pods using it: cleanup-29012345-r7t5k, web-6b7c8d9e0f-a1b2c

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding default-edit -n shop -o yaml; kubectl get clusterrole edit -o yaml
- create on serviceaccounts/token mints a token for any ServiceAccount in scope (TokenRequest API), so the subject can act as all of them.
- ClusterRole edit is a built-in default role that the API server restores at startup, so do not edit it. Proposed (HUMAN-RUN): bind a narrower custom role instead and delete RoleBinding shop/default-edit. Blast radius: token requests by ServiceAccount shop/default for other ServiceAccounts fail with 403. Rollback: save the object first (kubectl get rolebinding default-edit -n shop -o yaml > backup.yaml) and re-apply that file.

### 5. The default ServiceAccount of namespace shop has RBAC bindings, which every pod without its own serviceAccountName inherits

- **Severity:** medium
- **Object:** `serviceaccount/shop/default`
- **Finding id:** `rbac.default_sa_bound`

Evidence:

- RoleBinding shop/default-edit -> ClusterRole edit (namespace shop)
- Running pods using it: cleanup-29012345-r7t5k, web-6b7c8d9e0f-a1b2c

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding default-edit -n shop -o yaml; kubectl get clusterrole edit -o yaml
- Every pod in namespace shop that does not set serviceAccountName runs as this ServiceAccount and inherits these permissions.
- Proposed (HUMAN-RUN): create a dedicated ServiceAccount for the workload that needs the role, set serviceAccountName in its pod template, and move the binding to it. Blast radius: pods that still use the default ServiceAccount lose these permissions. Rollback: save the object first (kubectl get rolebinding default-edit -n shop -o yaml > backup.yaml) and re-apply that file.

### 6. ServiceAccount shop/default can read Secrets in namespace shop

- **Severity:** medium
- **Object:** `serviceaccount/shop/default`
- **Finding id:** `rbac.secrets_read`

Evidence:

- RoleBinding shop/default-edit -> ClusterRole edit (namespace shop): get, list, watch secrets
- Running pods using it: cleanup-29012345-r7t5k, web-6b7c8d9e0f-a1b2c

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding default-edit -n shop -o yaml; kubectl get clusterrole edit -o yaml
- A workload that only mounts a Secret as a volume or environment variable needs no RBAC on Secrets at all.
- list and watch return the data of every Secret in scope; if API reads are needed, keep only get and restrict it with resourceNames.
- ClusterRole edit is a built-in default role that the API server restores at startup, so do not edit it. Proposed (HUMAN-RUN): bind a narrower custom role instead and delete RoleBinding shop/default-edit. Blast radius: ServiceAccount shop/default can no longer read other Secrets, and code that lists Secrets fails with 403. Rollback: save the object first (kubectl get rolebinding default-edit -n shop -o yaml > backup.yaml) and re-apply that file.

### 7. User dev@example.com can exec into or attach to pods in namespace shop

- **Severity:** medium
- **Object:** `user/dev@example.com`
- **Finding id:** `rbac.pod_exec`

Evidence:

- RoleBinding shop/dev-debugger -> Role debugger (namespace shop): pods/attach (get), pods/exec (get); get alone opens exec and attach sessions over WebSockets unless the API server requires create (AuthorizePodWebsocketUpgradeCreatePermission, on by default since Kubernetes 1.35)

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding dev-debugger -n shop -o yaml; kubectl get role debugger -n shop -o yaml
- exec and attach run commands inside the pods in scope, so the subject can read their files, environment and mounted ServiceAccount tokens.
- Proposed (HUMAN-RUN): edit Role debugger to remove pods/exec and pods/attach (grant debugging access separately, for a limited time), and apply the change from source control. Blast radius: kubectl exec and attach by User dev@example.com fail with 403. Rollback: save the object first (kubectl get role debugger -n shop -o yaml > backup.yaml) and re-apply that file.

### 8. RoleBinding shop/legacy-reader references Role legacy-reader, which does not exist

- **Severity:** low
- **Object:** `rolebinding/shop/legacy-reader`
- **Finding id:** `rbac.dangling_role`

Evidence:

- Subjects: Group shop-readers
- Nothing is granted today, but creating a Role named legacy-reader in namespace shop grants it to these subjects at once.

Next steps (read-only unless marked HUMAN-RUN):

- Read the binding: kubectl get rolebinding legacy-reader -n shop -o yaml
- Proposed (HUMAN-RUN): delete the binding if the role was removed on purpose, or restore the role from source control. Blast radius: none today, because the role does not exist. Rollback: save the object first (kubectl get rolebinding legacy-reader -n shop -o yaml > backup.yaml) and re-apply that file.

### 9. ServiceAccount shop/checkout can read Secrets in namespace shop (only named Secrets)

- **Severity:** low
- **Object:** `serviceaccount/shop/checkout`
- **Finding id:** `rbac.secrets_read`

Evidence:

- RoleBinding shop/checkout-tls -> Role tls-reader (namespace shop): get secrets (only checkout-tls)
- Running pods using it: checkout-5c8d7f9b4-m3k8p

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding checkout-tls -n shop -o yaml; kubectl get role tls-reader -n shop -o yaml
- A workload that only mounts a Secret as a volume or environment variable needs no RBAC on Secrets at all.
- list and watch return the data of every Secret in scope; if API reads are needed, keep only get and restrict it with resourceNames.
- Proposed (HUMAN-RUN): edit Role tls-reader to narrow the Secrets rule to verbs [get] with resourceNames listing the Secrets it needs, and apply the change from source control. Blast radius: ServiceAccount shop/checkout can no longer read other Secrets, and code that lists Secrets fails with 403. Rollback: save the object first (kubectl get role tls-reader -n shop -o yaml > backup.yaml) and re-apply that file.

### Notes

- Audited 17 ClusterRoleBinding(s), 6 RoleBinding(s), 24 ClusterRole(s), 3 Role(s), 9 ServiceAccount(s) and 3 running pod(s); 9 problem(s) found.
- 7 finding(s) about built-in identities and roles (system: subjects and ClusterRoles, default bindings, kubeadm:cluster-admins) are not shown (pass --include-system to show them).
- 10 finding(s) outside namespace shop are not shown (cluster-wide grants to users and groups, and other namespaces); run without -n for the whole cluster.
- Aggregated ClusterRole(s) with no rules filled in were resolved from their aggregationRule selectors: monitoring.
