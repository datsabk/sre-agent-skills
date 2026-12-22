## RBAC audit

Context: `kind-sre-agent-skills` · Scope: cluster · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**6 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | pod/sre-rbac/uses-deployer | Pod sre-rbac/uses-deployer mounts the API token of ServiceAccount sre-rbac/deployer, which has critical RBAC findings |
| 2 | critical | serviceaccount/sre-rbac/deployer | ServiceAccount sre-rbac/deployer is bound to cluster-admin in all namespaces |
| 3 | high | serviceaccount/sre-rbac/ops | ServiceAccount sre-rbac/ops holds privilege-escalation verbs (bind, escalate) in namespace sre-rbac |
| 4 | high | serviceaccount/sre-rbac/ops | ServiceAccount sre-rbac/ops is granted every verb on every resource through wildcards in namespace sre-rbac |
| 5 | medium | rolebinding/sre-rbac/ghost | RoleBinding sre-rbac/ghost grants Role secret-reader to ServiceAccount sre-rbac/ghost, which does not exist |
| 6 | medium | serviceaccount/sre-rbac/reader | ServiceAccount sre-rbac/reader can read Secrets in namespace sre-rbac |

### 1. Pod sre-rbac/uses-deployer mounts the API token of ServiceAccount sre-rbac/deployer, which has critical RBAC findings

- **Severity:** critical
- **Object:** `pod/sre-rbac/uses-deployer`
- **Finding id:** `rbac.pod_privileged_token`

Evidence:

- Pods: uses-deployer (Running)
- API token mounted from projected volume kube-api-access-h5d2c
- rbac.cluster_admin (critical): ServiceAccount sre-rbac/deployer is bound to cluster-admin in all namespaces

Next steps (read-only unless marked HUMAN-RUN):

- Any process in these pods, including an attacker after a remote-code-execution bug, can read the token at /var/run/secrets/kubernetes.io/serviceaccount/token and call the API as ServiceAccount sre-rbac/deployer.
- If the application never calls the Kubernetes API, it does not need the token.
- Proposed (HUMAN-RUN): set automountServiceAccountToken: false in the pod template (or give the workload a dedicated ServiceAccount with only the rules it uses) and roll it out from source control. Blast radius: the pods restart, and API calls from them fail with 401 if the application did use the token. Rollback: revert the manifest change (for a Deployment: kubectl rollout undo).

### 2. ServiceAccount sre-rbac/deployer is bound to cluster-admin in all namespaces

- **Severity:** critical
- **Object:** `serviceaccount/sre-rbac/deployer`
- **Finding id:** `rbac.cluster_admin`

Evidence:

- ClusterRoleBinding sre-rbac-deployer-admin -> ClusterRole cluster-admin (all namespaces)
- These rules also allow everything the narrower checks look for (reading Secrets, escalate, bind and impersonate, exec, token creation, creating workloads), so those are not listed separately.
- Running pods using it: uses-deployer

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get clusterrolebinding sre-rbac-deployer-admin -o yaml; kubectl get clusterrole cluster-admin -o yaml
- RBAC objects show what is allowed, not what is used: check the API server audit log or the workload's code for the calls ServiceAccount sre-rbac/deployer really makes before narrowing it.
- Proposed (HUMAN-RUN): replace the cluster-admin binding with a Role that lists only the verbs and resources it uses, bound by a RoleBinding in the namespace where it works, then delete ClusterRoleBinding sre-rbac-deployer-admin. Blast radius: every API call by ServiceAccount sre-rbac/deployer outside the new rules fails with 403 Forbidden. Rollback: save the object first (kubectl get clusterrolebinding sre-rbac-deployer-admin -o yaml > backup.yaml) and re-apply that file.

### 3. ServiceAccount sre-rbac/ops holds privilege-escalation verbs (bind, escalate) in namespace sre-rbac

- **Severity:** high
- **Object:** `serviceaccount/sre-rbac/ops`
- **Finding id:** `rbac.escalation_verbs`

Evidence:

- RoleBinding sre-rbac/ops-escalator -> ClusterRole sre-rbac-escalator (namespace sre-rbac): escalate roles, bind roles
- No running pod uses this ServiceAccount.

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding ops-escalator -n sre-rbac -o yaml; kubectl get clusterrole sre-rbac-escalator -o yaml
- escalate lets a subject create or edit roles with permissions it does not hold, bind lets it bind roles it does not hold, and impersonate lets it act as another user, group or ServiceAccount.
- Keep these verbs for RBAC administrators; a controller that must bind roles should name them with resourceNames.
- Proposed (HUMAN-RUN): edit ClusterRole sre-rbac-escalator to remove the bind, escalate verb(s), and apply the change from source control. Blast radius: ServiceAccount sre-rbac/ops can no longer grant or assume permissions beyond its own. Rollback: save the object first (kubectl get clusterrole sre-rbac-escalator -o yaml > backup.yaml) and re-apply that file.

### 4. ServiceAccount sre-rbac/ops is granted every verb on every resource through wildcards in namespace sre-rbac

- **Severity:** high
- **Object:** `serviceaccount/sre-rbac/ops`
- **Finding id:** `rbac.wildcard`

Evidence:

- RoleBinding sre-rbac/ops-everything -> Role everything (namespace sre-rbac): * on * [*]
- These rules also allow everything the narrower checks look for (reading Secrets, escalate, bind and impersonate, exec, token creation, creating workloads), so those are not listed separately.
- No running pod uses this ServiceAccount.

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding ops-everything -n sre-rbac -o yaml; kubectl get role everything -n sre-rbac -o yaml
- Wildcards also grant every resource and verb added later by upgrades and CRDs; list the explicit verbs, resources and API groups instead.
- Proposed (HUMAN-RUN): edit Role everything to replace the wildcards with explicit rules, and apply the change from source control. Blast radius: every subject bound to the role loses the permissions that are not listed. Rollback: save the object first (kubectl get role everything -n sre-rbac -o yaml > backup.yaml) and re-apply that file.

### 5. RoleBinding sre-rbac/ghost grants Role secret-reader to ServiceAccount sre-rbac/ghost, which does not exist

- **Severity:** medium
- **Object:** `rolebinding/sre-rbac/ghost`
- **Finding id:** `rbac.dangling_subject`

Evidence:

- Missing subject(s): ServiceAccount sre-rbac/ghost
- RoleBinding sre-rbac/ghost -> Role secret-reader (namespace sre-rbac) would grant: get,list on secrets [core]
- Would allow: rbac.secrets_read (medium)

Next steps (read-only unless marked HUMAN-RUN):

- Read the binding: kubectl get rolebinding ghost -n sre-rbac -o yaml
- Anyone allowed to create ServiceAccounts in sre-rbac can create ghost and receive these permissions at once; a ServiceAccount deleted and re-created later inherits them too.
- Proposed (HUMAN-RUN): delete the binding, or remove the missing subject from it. Blast radius: none today, because the ServiceAccount does not exist. Rollback: save the object first (kubectl get rolebinding ghost -n sre-rbac -o yaml > backup.yaml) and re-apply that file.

### 6. ServiceAccount sre-rbac/reader can read Secrets in namespace sre-rbac

- **Severity:** medium
- **Object:** `serviceaccount/sre-rbac/reader`
- **Finding id:** `rbac.secrets_read`

Evidence:

- RoleBinding sre-rbac/reader-secret-reader -> Role secret-reader (namespace sre-rbac): get, list secrets
- No running pod uses this ServiceAccount.

Next steps (read-only unless marked HUMAN-RUN):

- Read the bindings and roles: kubectl get rolebinding reader-secret-reader -n sre-rbac -o yaml; kubectl get role secret-reader -n sre-rbac -o yaml
- A workload that only mounts a Secret as a volume or environment variable needs no RBAC on Secrets at all.
- list and watch return the data of every Secret in scope; if API reads are needed, keep only get and restrict it with resourceNames.
- Proposed (HUMAN-RUN): edit Role secret-reader to narrow the Secrets rule to verbs [get] with resourceNames listing the Secrets it needs, and apply the change from source control. Blast radius: ServiceAccount sre-rbac/reader can no longer read other Secrets, and code that lists Secrets fails with 403. Rollback: save the object first (kubectl get role secret-reader -n sre-rbac -o yaml > backup.yaml) and re-apply that file.

### Notes

- Audited 10 ClusterRoleBinding(s), 4 RoleBinding(s), 15 ClusterRole(s), 2 Role(s), 9 ServiceAccount(s) and 3 running pod(s); 6 problem(s) found.
- 7 finding(s) about built-in identities and roles (system: subjects and ClusterRoles, default bindings, kubeadm:cluster-admins) are not shown (pass --include-system to show them).
