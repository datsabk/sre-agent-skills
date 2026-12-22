#!/usr/bin/env bash
# rbac-audit.sh - read-only audit of Kubernetes RBAC: over-privileged subjects,
# dangling bindings, pods that mount privileged tokens, and who-can questions
# answered from RBAC objects. Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="rbac-audit"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: rbac-audit.sh [-n NAMESPACE] [--subject KIND:NAME[:NAMESPACE]] [options]
       rbac-audit.sh --who-can VERB RESOURCE[.GROUP][/SUBRESOURCE] [-n NAMESPACE]

Audits RBAC for over-privileged subjects: cluster-admin bindings, wildcards,
Secret readers, escalate/bind/impersonate, exec/attach, token creation,
nodes/proxy, workloads in kube-system and anonymous access; default
ServiceAccounts with bindings; dangling bindings; and running pods that mount
the token of a ServiceAccount with high-severity findings. --who-can lists the
subjects allowed an action, computed from RBAC objects without impersonation.
Read-only; Secret objects are never read.

Options:
  -n, --namespace NS      Only findings for NS (its RoleBindings, ServiceAccounts
                          and pods); with --who-can, access inside NS
      --who-can VERB RES  Who can VERB RES, for example: get secrets,
                          create pods/exec, list deployments.apps
      --subject KIND:NAME[:NAMESPACE]
                          Only this ServiceAccount, User or Group, plus the list
                          of everything it is granted (ServiceAccount:NAME uses -n)
      --include-system    Also report built-in system: subjects and ClusterRoles
      --context CTX       kubeconfig context to use
      --json              Print the machine-readable report
      --from-dir DIR      Analyze a saved capture instead of the live cluster
      --save-dir DIR      Also save sanitized captures to DIR (for bug reports)
  -h, --help              Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
WHO_VERB=""
WHO_RES=""
SUBJECT=""
INCLUDE_SYSTEM=false
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --who-can)
      [ $# -ge 3 ] || ro_usage_error "--who-can requires VERB and RESOURCE"
      WHO_VERB=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
      WHO_RES=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]')
      shift 3
      ;;
    --subject)
      [ $# -ge 2 ] || ro_usage_error "--subject requires KIND:NAME[:NAMESPACE]"
      SUBJECT="$2"
      shift 2
      ;;
    --subject=*)
      SUBJECT="${1#*=}"
      shift
      ;;
    --include-system)
      INCLUDE_SYSTEM=true
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *) ro_usage_error "unexpected argument: $1" ;;
  esac
done
if [ "$RO_ALL_NS" = 1 ] && [ -n "$RO_NS" ]; then ro_usage_error "-n and -A cannot be combined"; fi
if [ -n "$WHO_VERB" ] || [ -n "$WHO_RES" ]; then
  case "$WHO_VERB" in
    '' | *[!a-z*:-]*) ro_usage_error "invalid verb '$WHO_VERB' (for example get, list, create, bind)" ;;
  esac
  case "$WHO_RES" in
    '' | /* | */ | *//* | */*/* | *[!a-z0-9.*/-]*)
      ro_usage_error "invalid resource '$WHO_RES' (RESOURCE[.GROUP][/SUBRESOURCE], for example secrets, pods/exec, deployments.apps)"
      ;;
  esac
fi

SUBJ_KIND=""
SUBJ_NAME=""
SUBJ_NS=""
if [ -n "$SUBJECT" ]; then
  kind="${SUBJECT%%:*}"
  rest="${SUBJECT#*:}"
  if [ "$kind" = "$SUBJECT" ] || [ -z "$rest" ]; then
    ro_usage_error "--subject must be KIND:NAME[:NAMESPACE], for example ServiceAccount:deployer:shop or Group:devs"
  fi
  case "$(printf '%s' "$kind" | tr '[:upper:]' '[:lower:]')" in
    serviceaccount | sa)
      SUBJ_KIND=ServiceAccount
      SUBJ_NAME="${rest%%:*}"
      if [ "$SUBJ_NAME" != "$rest" ]; then SUBJ_NS="${rest#*:}"; else SUBJ_NS="$RO_NS"; fi
      case "$SUBJ_NAME$SUBJ_NS" in
        *:*) ro_usage_error "a ServiceAccount subject is ServiceAccount:NAME:NAMESPACE" ;;
      esac
      if [ -z "$SUBJ_NAME" ] || [ -z "$SUBJ_NS" ]; then
        ro_usage_error "a ServiceAccount subject needs a namespace: ServiceAccount:NAME:NAMESPACE (or -n NAMESPACE)"
      fi
      ;;
    user)
      SUBJ_KIND=User
      SUBJ_NAME="$rest"
      ;;
    group)
      SUBJ_KIND=Group
      SUBJ_NAME="$rest"
      ;;
    *) ro_usage_error "unknown subject kind '$kind': use ServiceAccount, User or Group" ;;
  esac
fi

ro_init
if [ -n "$RO_NS" ]; then RO_SCOPE="namespace $RO_NS"; else RO_SCOPE="cluster"; fi

# Everything is computed from RBAC objects. The --who-can resource is only ever
# passed to jq, never to kubectl, so "--who-can get secrets" reads no Secrets.
collect clusterroles get clusterroles -o json
collect clusterrolebindings get clusterrolebindings -o json
collect roles get roles -A -o json
collect rolebindings get rolebindings -A -o json
collect serviceaccounts get serviceaccounts -A -o json
if [ -n "$RO_NS" ]; then
  collect_opt pods get pods -n "$RO_NS" -o json
else
  collect_opt pods get pods -A -o json
fi

# The query options reach rbac.jq as one more capture (options.json).
options_json() {
  jq -n --arg ns "$RO_NS" --arg verb "$WHO_VERB" --arg res "$WHO_RES" \
    --arg sk "$SUBJ_KIND" --arg sn "$SUBJ_NAME" --arg sns "$SUBJ_NS" --argjson sys "$INCLUDE_SYSTEM" \
    '{namespace: $ns, include_system: $sys,
      who_can: (if $verb == "" then null else {verb: $verb, resource: $res} end),
      subject: (if $sk == "" then null else {kind: $sk, name: $sn, namespace: (if $sns == "" then null else $sns end)} end)}'
}
ro_default options "$(options_json)"

ro_report "$RO_DIR/rbac.jq"
