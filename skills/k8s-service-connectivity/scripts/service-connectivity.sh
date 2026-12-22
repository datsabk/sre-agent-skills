#!/usr/bin/env bash
# service-connectivity.sh - read-only analysis of why traffic cannot reach a
# Kubernetes Service: selector, readiness, ports, EndpointSlices, traffic
# policies, NetworkPolicies and cluster DNS. Part of sre-agent-skills
# (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="service-connectivity"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: service-connectivity.sh -n NAMESPACE SERVICE [options]

Explains why traffic cannot reach a Service: a selector that matches no pods,
pods that are not Ready, a targetPort no container exposes, traffic policies,
NetworkPolicies that isolate the backends, and cluster DNS health. Read-only.

Options:
  -n, --namespace NS          Namespace of the Service (required unless --from-dir)
  SERVICE                     Service name (required unless --from-dir)
      --from-namespace NS     Namespace of the client, to evaluate NetworkPolicies
      --from-labels K=V,...   Labels of the client pod (default namespace: -n)
      --port P                Only this Service port (name or number)
      --context CTX           kubeconfig context to use
      --json                  Print the machine-readable report
      --from-dir DIR          Analyze a saved capture instead of the live cluster
      --save-dir DIR          Also save sanitized captures to DIR (for bug reports)
  -h, --help                  Show this help

Without --from-namespace/--from-labels the report lists which policies isolate
the backends. With them it says whether that client is allowed.

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
SERVICE=""
FROM_NS=""
FROM_LABELS=""
HAVE_FROM_LABELS=0
PORT=""
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --from-namespace)
      if [ $# -lt 2 ] || [ -z "$2" ]; then ro_usage_error "$1 requires a value"; fi
      FROM_NS="$2"
      shift 2
      ;;
    --from-namespace=*)
      FROM_NS="${1#*=}"
      shift
      ;;
    --from-labels)
      if [ $# -lt 2 ] || [ -z "$2" ]; then ro_usage_error "$1 requires a value"; fi
      FROM_LABELS="$2"
      HAVE_FROM_LABELS=1
      shift 2
      ;;
    --from-labels=*)
      FROM_LABELS="${1#*=}"
      HAVE_FROM_LABELS=1
      shift
      ;;
    --port)
      if [ $# -lt 2 ] || [ -z "$2" ]; then ro_usage_error "$1 requires a value"; fi
      PORT="$2"
      shift 2
      ;;
    --port=*)
      PORT="${1#*=}"
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *)
      [ -z "$SERVICE" ] || ro_usage_error "only one SERVICE can be given (got '$SERVICE' and '$1')"
      SERVICE="$1"
      shift
      ;;
  esac
done
if [ "$RO_ALL_NS" = 1 ]; then ro_usage_error "-A is not supported; pass -n NAMESPACE"; fi
if [ -z "$RO_FROM_DIR" ]; then
  [ -n "$RO_NS" ] || ro_usage_error "-n NAMESPACE is required"
  [ -n "$SERVICE" ] || ro_usage_error "SERVICE is required"
fi
if [ "$HAVE_FROM_LABELS" = 1 ]; then
  [ -n "$FROM_LABELS" ] || ro_usage_error "--from-labels requires K=V pairs"
  IFS=',' read -r -a pairs <<<"$FROM_LABELS"
  for pair in ${pairs[@]+"${pairs[@]}"}; do
    case "$pair" in
      =* | *!=* | *==*) ro_usage_error "--from-labels takes K=V pairs separated by commas (got '$pair')" ;;
      *=*) ;;
      *) ro_usage_error "--from-labels takes K=V pairs separated by commas (got '$pair')" ;;
    esac
  done
fi
ro_init

# The question being asked is part of the capture, so a saved capture replays
# with the same client and port. Flags given on replay override it.
if [ -n "$RO_FROM_DIR" ] && [ -f "$RO_FROM_DIR/query.json" ]; then
  cp "$RO_FROM_DIR/query.json" "$RO_WORK/.query.base"
else
  echo '{}' >"$RO_WORK/.query.base"
fi
jq --arg service "$SERVICE" --arg ns "$RO_NS" --arg port "$PORT" \
  --arg from_ns "$FROM_NS" --arg from_labels "$FROM_LABELS" --argjson have_labels "$HAVE_FROM_LABELS" '
  ((if $service != "" then {service: $service} else {} end)
   + (if $ns != "" then {namespace: $ns} else {} end)
   + (if $port != "" then {port: $port} else {} end)
   + (if $from_ns != "" then {from_namespace: $from_ns} else {} end)
   + (if $have_labels == 1 then
        {from_labels: ($from_labels | split(",") | map(select(length > 0) | index("=") as $i
          | {key: .[0:$i], value: .[($i + 1):]}) | from_entries)}
      else {} end)) as $cli
  | {service: null, namespace: null, port: null, from_namespace: null, from_labels: null} + . + $cli
  | if .from_labels != null and .from_namespace == null then .from_namespace = .namespace else . end
  | .port = (if .port == null then null else (.port | tostring) end)' \
  "$RO_WORK/.query.base" >"$RO_WORK/query.json"

collect service get service "$SERVICE" -n "$RO_NS" -o json
if [ -z "$SERVICE" ]; then
  SERVICE=$(jq -r '.metadata.name // empty' "$RO_WORK/service.json")
  RO_NS=$(jq -r '.metadata.namespace // empty' "$RO_WORK/service.json")
fi
# In replay the source namespace may come from the saved query.
FROM_NS=$(jq -r --arg ns "$RO_NS" '.from_namespace // empty | if . == "" then $ns else . end' "$RO_WORK/query.json")

collect_opt endpointslices get endpointslices -n "$RO_NS" -l "kubernetes.io/service-name=$SERVICE" -o json
collect pods get pods -n "$RO_NS" -o json
collect_opt netpols get networkpolicies -n "$RO_NS" -o json
if [ -n "$FROM_NS" ] && [ "$FROM_NS" != "$RO_NS" ]; then
  collect_opt source_netpols get networkpolicies -n "$FROM_NS" -o json
fi
ro_default source_netpols null
collect_opt namespaces get namespaces -o json
collect_opt dns_deployments get deployments -n kube-system -l k8s-app=kube-dns -o json
collect_opt dns_endpointslices get endpointslices -n kube-system -l kubernetes.io/service-name=kube-dns -o json
# Node names are needed only to say which nodes lack a local endpoint.
if jq -e '(.spec.externalTrafficPolicy // "") == "Local" or (.spec.internalTrafficPolicy // "") == "Local"' \
  "$RO_WORK/service.json" >/dev/null; then
  collect_opt nodes get nodes -o json
fi
ro_default nodes null

RO_SCOPE=$(jq -r --arg svc "$SERVICE" --arg ns "$RO_NS" '
  "service \($ns)/\($svc)"
  + (if .port != null then " port \(.port)" else "" end)
  + (if .from_namespace != null then
       " from namespace \(.from_namespace)"
       + (if .from_labels != null then " pods " + (.from_labels | to_entries | map("\(.key)=\(.value)") | join(",")) else "" end)
     else "" end)' "$RO_WORK/query.json")

ro_report "$RO_DIR/connectivity.jq"
