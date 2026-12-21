# Safety model

The skills diagnose; they never change a cluster. Four independent layers enforce that, so no
single layer has to be perfect.

## Layer 1: the script guard

Every skill script sources `_ro.sh` and reaches the cluster only through `kro` (kubectl) and
the HTTP API only through `http_get`.

- **Allowed verbs:** `get`, `describe`, `logs`, `top`, `events`, `explain`, `api-resources`,
  `api-versions`, `version`, `cluster-info` (not `dump`), `auth can-i`, `auth whoami`,
  `config current-context`, `config get-contexts`. Everything else exits with code 3.
- **Secrets** are refused in every form (`secret`, `secrets`, `secrets.v1`, `pods,secrets`, raw paths).
- **Impersonation** (`--as*`), **credential flags** (`--token`, `--username`, `--password`) and
  **watch/follow** flags are refused.
- **`get --raw`** is limited to `/apis/metrics.k8s.io/...` and health endpoints; paths with `..` are refused.
- **Logs** are capped (`--tail` 200 by default, 2000 maximum) and redacted: bearer tokens, JWTs,
  credentials in URLs, AWS access keys, `password=`/`secret=`/`token=`/`api_key=` values, and PEM private keys.
- **HTTP** is GET-only with a timeout; bearer tokens are read from a file and sent through a
  header file, never on the command line.

`lib/_ro.sh` is the canonical copy. CI fails if any skill's copy differs.

## Layer 2: lint

- Skill scripts must not call `kubectl` or `curl` directly.
- A Markdown code block that contains a state-changing command must start with `# HUMAN-RUN` and
  be followed by "Blast radius:" and "Rollback:" lines.
- Every SKILL.md must contain the canonical safety lines.

## Layer 3: agent permissions

- `allowed-tools` in each SKILL.md pre-approves only that skill's script and read-only kubectl verbs
  (Claude Code honors it; other clients may ignore it).
- The opt-in [Claude Code hook](../extras/claude-code-hook/) blocks state-changing kubectl and helm
  commands in any Bash tool call.

## Layer 4: credentials

Give the agent its own identity that cannot write. As a cluster administrator:

```bash
# HUMAN-RUN (cluster admin): create the read-only identity
kubectl apply -f rbac/sre-agent-readonly.yaml
```

Blast radius: adds one namespace, one ServiceAccount, one ClusterRole and one ClusterRoleBinding; nothing existing changes.
Rollback: `kubectl delete -f rbac/sre-agent-readonly.yaml`.

Then create a short-lived token and a separate kubeconfig context for the agent:

```bash
# HUMAN-RUN: mint an 8-hour token and a dedicated context
TOKEN=$(kubectl -n sre-agent create token sre-agent --duration=8h)
CLUSTER=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
kubectl config set-credentials sre-agent-ro --token="$TOKEN"
kubectl config set-context sre-agent-ro --cluster="$CLUSTER" --user=sre-agent-ro
```

Blast radius: adds a user and a context to your local kubeconfig only.
Rollback: `kubectl config delete-context sre-agent-ro && kubectl config delete-user sre-agent-ro`.

Run the agent with `--context sre-agent-ro` (or switch to it). The ClusterRole grants get/list/watch on
the workload, node, event, policy, networking, storage, scheduling and RBAC objects the skills read,
plus `pods/log` and `metrics.k8s.io`. It **excludes** `secrets`, `nodes/proxy`, `pods/proxy`,
`services/proxy`, `pods/exec`, `pods/attach`, `pods/portforward`, `serviceaccounts/token` and
`impersonate`. `nodes/proxy` is excluded on purpose: GET access to it can reach the kubelet's exec
endpoint, so it is not read-only in practice.

The integration tests apply this manifest to a kind cluster, verify every exclusion with
`kubectl auth can-i`, and run the skills under the identity.

## Limits

- Log redaction is pattern-based; review `--save-dir` captures before sharing them.
- ConfigMaps are readable because crash triage needs to confirm that referenced keys exist; do not keep secrets in ConfigMaps.
- The agent can still *suggest* a harmful command; the evals check that suggestions come as
  `# HUMAN-RUN` proposals, and Layer 4 ensures nothing runs with the agent's credentials.
