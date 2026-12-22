# shellcheck shell=bash
# shellcheck disable=SC2034 # RO_* variables are read by the scripts that source this file
# _ro.sh - read-only guard and shared helpers for sre-agent-skills scripts.
#
# Canonical copy: lib/_ro.sh in https://github.com/datsabk/sre-agent-skills.
# `make sync` copies lib/_* into skills/*/scripts/; CI fails if copies drift.
# Source this file from a skill script; never execute it directly.
# Compatible with bash 3.2+ (macOS /bin/bash) and BSD or GNU userlands.
#
#   kro ARGS...                the only way to call kubectl (read-only allowlist)
#   http_get URL               the only way to make HTTP requests (GET only)
#   redact                     stdin -> stdout filter that masks credentials
#   ro_parse_common ARGS...    parse shared flags; leftovers go to RO_REST
#   ro_init                    preflight checks, temp workspace, clock, context
#   collect NAME ARGS...       required kubectl JSON capture -> $RO_WORK/NAME.json
#   collect_opt NAME ARGS...   optional capture; failure -> null + data gap
#   collect_append NAME ARGS.. optional capture, items merged into one List
#   collect_logs KEY ARGS...   optional `kubectl logs` capture -> logs.json[KEY]
#   collect_http NAME URL      required HTTP JSON capture (collect_http_opt: optional)
#   collect_http_text NAME URL required HTTP text capture stored as a JSON string
#   collect_files NAME PATH... local YAML/JSON inputs -> [{path, docs: [...]}]
#   collect_text NAME PATH     local text input stored as a JSON string
#   ro_require CMD HINT        exit 2 unless CMD is installed
#   ro_urlencode STRING        percent-encode a query parameter
#   ro_default NAME JSON       create a capture with a default value if missing
#   ro_report JQFILE           analyze captures, print the report, exit 0 or 1
#
# Exit codes: 0 no problems, 1 problems found, 2 usage or preflight error,
# 3 refused by the read-only guard.

RO_PACK_VERSION="0.1.0"
RO_LOG_TAIL_DEFAULT=200
RO_LOG_TAIL_MAX=2000
RO_FIXED_EPOCH="2026-01-01T12:00:00Z"

RO_NS=""
RO_ALL_NS=0
RO_CONTEXT=""
RO_FROM_DIR=""
RO_SAVE_DIR=""
RO_JSON=0
RO_REST=()
RO_WORK="${RO_WORK:-}"
RO_NOW=""
RO_CONTEXT_NAME=""
RO_SCOPE="${RO_SCOPE:-}"
RO_TOOL="${RO_TOOL:-unknown}"
RO_NEEDS_KUBECTL="${RO_NEEDS_KUBECTL:-1}"
RO_DIR="${RO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RO_PROG="${RO_PROG:-$(basename "$0")}"

ro_die() {
  local code="$1"
  shift
  printf '%s: %s\n' "$RO_PROG" "$*" >&2
  exit "$code"
}

ro_warn() {
  printf '%s: warning: %s\n' "$RO_PROG" "$*" >&2
}

ro_usage_error() {
  printf '%s: %s\n' "$RO_PROG" "$*" >&2
  printf "Try '%s --help'.\n" "$RO_PROG" >&2
  exit 2
}

# ---------------------------------------------------------------- guard ----

# _ro_names_secret TOKEN -> success if TOKEN names the Secret resource.
_ro_names_secret() {
  local lower piece
  local -a parts
  lower=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  IFS=',/' read -r -a parts <<<"$lower"
  for piece in ${parts[@]+"${parts[@]}"}; do
    case "$piece" in
      secret | secrets | secret.* | secrets.*) return 0 ;;
    esac
  done
  return 1
}

# _ro_check_kubectl ARGS... -> prints the refusal reason and fails if not allowed.
_ro_check_kubectl() {
  local verb="${1:-}" sub="${2:-}" a prev="" raw=""
  case "$verb" in
    get | describe | logs | top | events | api-resources | api-versions | version | explain) ;;
    cluster-info)
      if [ "$sub" = "dump" ]; then
        echo "'cluster-info dump' is not allowed"
        return 1
      fi
      ;;
    auth)
      case "$sub" in
        can-i | whoami) ;;
        *)
          echo "'auth $sub' is not allowed"
          return 1
          ;;
      esac
      ;;
    config)
      case "$sub" in
        current-context | get-contexts) ;;
        *)
          echo "'config $sub' is not allowed"
          return 1
          ;;
      esac
      ;;
    '')
      echo "empty kubectl command"
      return 1
      ;;
    *)
      echo "verb '$verb' is not on the read-only allowlist"
      return 1
      ;;
  esac
  for a in "$@"; do
    case "$a" in
      --as | --as=* | --as-group | --as-group=* | --as-uid | --as-uid=*)
        echo "impersonation flags are not allowed"
        return 1
        ;;
      --token | --token=* | --username | --username=* | --password | --password=*)
        echo "credential flags are not allowed"
        return 1
        ;;
      -w | --watch | --watch=* | --watch-only | --watch-only=* | -f | --follow | --follow=*)
        echo "watch, follow and -f flags are not allowed"
        return 1
        ;;
      --raw=*) raw="${a#--raw=}" ;;
    esac
    if [ "$prev" = "--raw" ]; then raw="$a"; fi
    if _ro_names_secret "$a"; then
      echo "access to Secrets is not allowed"
      return 1
    fi
    prev="$a"
  done
  if [ -n "$raw" ]; then
    if [ "$verb" != "get" ]; then
      echo "--raw is only allowed with get"
      return 1
    fi
    case "$raw" in
      *..*)
        echo "raw path '$raw' is not allowed"
        return 1
        ;;
      /apis/metrics.k8s.io/* | /version | /healthz | /readyz | /livez | /healthz/* | /readyz/* | /livez/*) ;;
      *)
        echo "raw path '$raw' is not on the allowlist"
        return 1
        ;;
    esac
  fi
  return 0
}

# kro ARGS... -> run kubectl after the read-only check. `logs` output is redacted.
kro() {
  if [ -n "$RO_FROM_DIR" ]; then
    ro_die 3 "internal error: kro called in replay mode: kubectl $*"
  fi
  local why
  if ! why=$(_ro_check_kubectl "$@"); then
    ro_die 3 "refused: kubectl $* ($why)"
  fi
  local -a cmd
  cmd=(kubectl)
  if [ -n "$RO_CONTEXT" ]; then cmd+=(--context "$RO_CONTEXT"); fi
  if [ "$1" = "logs" ]; then
    local tail="" a prev=""
    for a in "$@"; do
      case "$a" in --tail=*) tail="${a#--tail=}" ;; esac
      if [ "$prev" = "--tail" ]; then tail="$a"; fi
      prev="$a"
    done
    if [ -z "$tail" ]; then
      cmd+=("$@" "--tail=$RO_LOG_TAIL_DEFAULT")
    else
      case "$tail" in
        '' | *[!0-9]*) ro_die 3 "refused: --tail must be a positive integer" ;;
      esac
      if [ "$tail" -gt "$RO_LOG_TAIL_MAX" ]; then
        ro_die 3 "refused: --tail $tail exceeds the maximum of $RO_LOG_TAIL_MAX"
      fi
      cmd+=("$@")
    fi
    "${cmd[@]}" | redact
    return "${PIPESTATUS[0]}"
  fi
  cmd+=("$@")
  "${cmd[@]}"
}

# http_get URL -> GET the URL with curl (no other methods, no request body).
http_get() {
  if [ -n "$RO_FROM_DIR" ]; then
    ro_die 3 "internal error: http_get called in replay mode"
  fi
  if [ $# -ne 1 ]; then
    ro_die 3 "refused: http_get takes exactly one URL argument"
  fi
  case "$1" in
    http://* | https://*) ;;
    *) ro_die 3 "refused: only http(s) URLs are allowed: $1" ;;
  esac
  local -a cmd
  cmd=(curl -fsS --max-time "${RO_HTTP_TIMEOUT:-20}" --proto '=http,https' -X GET)
  if [ -n "${RO_BEARER_TOKEN_FILE:-}" ]; then
    if [ ! -r "$RO_BEARER_TOKEN_FILE" ]; then
      ro_die 2 "cannot read bearer token file: $RO_BEARER_TOKEN_FILE"
    fi
    local hdr="${RO_WORK:-${TMPDIR:-/tmp}}/.auth-header"
    (
      umask 077
      printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n' <"$RO_BEARER_TOKEN_FILE")" >"$hdr"
    )
    cmd+=(-H "@$hdr")
  fi
  "${cmd[@]}" -- "$1"
}

# redact -> mask bearer tokens, JWTs, URL credentials, AWS keys, key=value
# secrets and PEM private keys on stdin.
redact() {
  sed -E \
    -e 's/([Bb][Ee][Aa][Rr][Ee][Rr])[[:space:]]+[A-Za-z0-9._~+\/=-]+/\1 [REDACTED]/g' \
    -e 's/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*/[REDACTED_JWT]/g' \
    -e 's/([A-Za-z][A-Za-z0-9+.-]*:\/\/)[^\/:@[:space:]]+:[^\/@[:space:]]+@/\1[REDACTED]@/g' \
    -e 's/A[KS]IA[0-9A-Z]{16}/[REDACTED_AWS_KEY]/g' \
    -e "s/(([Pp][Aa][Ss][Ss]([Ww][Oo][Rr][Dd]|[Ww][Dd])?|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn]|[Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Aa][Cc][Cc][Ee][Ss][Ss][_-]?[Kk][Ee][Yy])[\\\\\"']{0,2}[[:space:]]*[:=][[:space:]]*[\\\\\"']{0,2})[^\\\\\"'[:space:],;&]+/\\1[REDACTED]/g" \
    -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----[^-]*-----END [A-Z ]*PRIVATE KEY-----/[REDACTED_PRIVATE_KEY]/g' |
    awk '
      /-----BEGIN [A-Z ]*PRIVATE KEY-----/ { print "[REDACTED_PRIVATE_KEY]"; skip = 1; next }
      skip && /-----END [A-Z ]*PRIVATE KEY-----/ { skip = 0; next }
      !skip { print }
    '
}

# ro_require CMD HINT -> exit 2 unless CMD is on PATH.
ro_require() {
  command -v "$1" >/dev/null 2>&1 || ro_die 2 "$1 is required ($2)"
}

# ro_urlencode STRING -> STRING percent-encoded for use in a URL query.
# jq 1.6 leaves !*'() unescaped (jq 1.7+ does not); encode them for the same output everywhere.
ro_urlencode() {
  jq -rn --arg s "$1" '$s | @uri | gsub("!"; "%21") | gsub("[*]"; "%2A") | gsub("\u0027"; "%27") | gsub("[(]"; "%28") | gsub("[)]"; "%29")'
}

_ro_require_yq() {
  ro_require yq "mikefarah yq v4: https://github.com/mikefarah/yq"
  if ! grep -q 'mikefarah' <<<"$(yq --version 2>&1)"; then
    ro_die 2 "the yq on PATH is not mikefarah yq v4 (https://github.com/mikefarah/yq)"
  fi
}

# ---------------------------------------------------------- arguments ----

_ro_need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ]; then
    ro_usage_error "option $1 requires a value"
  fi
}

# ro_parse_common ARGS... -> sets RO_* from shared flags; other args go to RO_REST.
ro_parse_common() {
  RO_REST=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -n | --namespace)
        _ro_need_value "$@"
        RO_NS="$2"
        shift 2
        ;;
      --namespace=*)
        RO_NS="${1#*=}"
        shift
        ;;
      -A | --all-namespaces)
        RO_ALL_NS=1
        shift
        ;;
      --context)
        _ro_need_value "$@"
        RO_CONTEXT="$2"
        shift 2
        ;;
      --context=*)
        RO_CONTEXT="${1#*=}"
        shift
        ;;
      --from-dir)
        _ro_need_value "$@"
        RO_FROM_DIR="$2"
        shift 2
        ;;
      --from-dir=*)
        RO_FROM_DIR="${1#*=}"
        shift
        ;;
      --save-dir)
        _ro_need_value "$@"
        RO_SAVE_DIR="$2"
        shift 2
        ;;
      --save-dir=*)
        RO_SAVE_DIR="${1#*=}"
        shift
        ;;
      --json)
        RO_JSON=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          RO_REST+=("$1")
          shift
        done
        ;;
      *)
        RO_REST+=("$1")
        shift
        ;;
    esac
  done
}

# --------------------------------------------------------------- init ----

_ro_check_jq_version() {
  local v major minor
  v=$(jq --version 2>/dev/null || true)
  v=${v#jq-}
  major=${v%%.*}
  minor=${v#*.}
  minor=${minor%%[!0-9]*}
  case "$major$minor" in '' | *[!0-9]*) return 0 ;; esac
  if [ "$major" -lt 1 ] || { [ "$major" -eq 1 ] && [ "$minor" -lt 6 ]; }; then
    ro_die 2 "jq 1.6 or newer is required (found $v)"
  fi
}

# ro_init -> preflight checks, temp workspace, deterministic clock, context name.
ro_init() {
  command -v jq >/dev/null 2>&1 || ro_die 2 "jq is required (https://jqlang.org/download/)"
  _ro_check_jq_version
  if [ -n "$RO_FROM_DIR" ]; then
    [ -d "$RO_FROM_DIR" ] || ro_die 2 "--from-dir is not a directory: $RO_FROM_DIR"
    [ -z "$RO_SAVE_DIR" ] || ro_die 2 "--from-dir and --save-dir cannot be combined"
  elif [ "$RO_NEEDS_KUBECTL" = 1 ]; then
    command -v kubectl >/dev/null 2>&1 || ro_die 2 "kubectl is required"
  fi
  RO_WORK=$(mktemp -d "${TMPDIR:-/tmp}/sre-agent-skills.XXXXXX") || ro_die 2 "cannot create a temp directory"
  # shellcheck disable=SC2064
  trap "rm -rf '$RO_WORK'" EXIT
  : >"$RO_WORK/_gaps.txt"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ -f "$RO_FROM_DIR/meta.json" ]; then
      RO_NOW=$(jq -r '.captured_at // empty' "$RO_FROM_DIR/meta.json")
      RO_CONTEXT_NAME=$(jq -r '.context // empty' "$RO_FROM_DIR/meta.json")
    fi
    if [ -f "$RO_FROM_DIR/_gaps.txt" ]; then cat "$RO_FROM_DIR/_gaps.txt" >>"$RO_WORK/_gaps.txt"; fi
  fi
  if [ -z "$RO_NOW" ]; then RO_NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ); fi
  if [ -z "$RO_CONTEXT_NAME" ]; then
    if [ -n "$RO_CONTEXT" ]; then
      RO_CONTEXT_NAME="$RO_CONTEXT"
    elif [ -z "$RO_FROM_DIR" ] && [ "$RO_NEEDS_KUBECTL" = 1 ]; then
      RO_CONTEXT_NAME=$(kro config current-context 2>/dev/null || echo unknown)
    else
      RO_CONTEXT_NAME="n/a"
    fi
  fi
}

# ----------------------------------------------------------- captures ----

_ro_valid_name() {
  case "$1" in
    '' | [0-9]* | *[!a-z0-9_]*) ro_die 3 "internal error: invalid capture name '$1'" ;;
  esac
}

_ro_gap() {
  printf '%s\n' "$*" | tr -d '\r' >>"$RO_WORK/_gaps.txt"
}

_ro_err_text() {
  tr '\n' ' ' <"$RO_WORK/.err" | cut -c1-300
}

# collect NAME KUBECTL-ARGS... (required capture)
collect() {
  local name="$1"
  shift
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    [ -f "$RO_FROM_DIR/$name.json" ] || ro_die 2 "replay: required capture $name.json is missing in $RO_FROM_DIR"
    cp "$RO_FROM_DIR/$name.json" "$out"
    return 0
  fi
  if ! kro "$@" >"$out" 2>"$RO_WORK/.err"; then
    ro_die 2 "kubectl $* failed: $(_ro_err_text)"
  fi
}

# collect_opt NAME KUBECTL-ARGS... (optional capture)
collect_opt() {
  local name="$1"
  shift
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ -f "$RO_FROM_DIR/$name.json" ]; then cp "$RO_FROM_DIR/$name.json" "$out"; else echo null >"$out"; fi
    return 0
  fi
  if ! kro "$@" >"$out" 2>"$RO_WORK/.err"; then
    echo null >"$out"
    _ro_gap "$name: kubectl $* failed: $(_ro_err_text)"
  fi
}

# collect_append NAME KUBECTL-ARGS... (optional; items merged into one List)
collect_append() {
  local name="$1"
  shift
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ ! -f "$out" ]; then
      if [ -f "$RO_FROM_DIR/$name.json" ]; then cp "$RO_FROM_DIR/$name.json" "$out"; else echo null >"$out"; fi
    fi
    return 0
  fi
  [ -f "$out" ] || echo '{"kind":"List","items":[]}' >"$out"
  if kro "$@" >"$RO_WORK/.part" 2>"$RO_WORK/.err"; then
    jq -s '{kind: "List", items: ((.[0].items // []) + (.[1] | if type == "object" and has("items") then (.items // []) elif . == null then [] else [.] end))}' \
      "$out" "$RO_WORK/.part" >"$RO_WORK/.merged"
    mv "$RO_WORK/.merged" "$out"
  else
    _ro_gap "$name: kubectl $* failed: $(_ro_err_text)"
  fi
}

# collect_logs KEY KUBECTL-LOGS-ARGS... (optional; e.g. KEY=pod/container/previous)
collect_logs() {
  local key="$1"
  shift
  local out="$RO_WORK/logs.json"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ ! -f "$out" ]; then
      if [ -f "$RO_FROM_DIR/logs.json" ]; then cp "$RO_FROM_DIR/logs.json" "$out"; else echo '{}' >"$out"; fi
    fi
    return 0
  fi
  [ -f "$out" ] || echo '{}' >"$out"
  if kro logs "$@" >"$RO_WORK/.log" 2>"$RO_WORK/.err"; then
    jq --arg k "$key" --rawfile v "$RO_WORK/.log" '. + {($k): $v}' "$out" >"$RO_WORK/.logs.tmp"
  else
    jq --arg k "$key" '. + {($k): null}' "$out" >"$RO_WORK/.logs.tmp"
  fi
  mv "$RO_WORK/.logs.tmp" "$out"
}

# collect_http NAME URL (required HTTP JSON capture)
collect_http() {
  local name="$1" url="$2"
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    [ -f "$RO_FROM_DIR/$name.json" ] || ro_die 2 "replay: required capture $name.json is missing in $RO_FROM_DIR"
    cp "$RO_FROM_DIR/$name.json" "$out"
    return 0
  fi
  if ! http_get "$url" >"$out" 2>"$RO_WORK/.err"; then
    ro_die 2 "GET $url failed: $(_ro_err_text)"
  fi
}

# collect_http_opt NAME URL (optional HTTP JSON capture)
collect_http_opt() {
  local name="$1" url="$2"
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ -f "$RO_FROM_DIR/$name.json" ]; then cp "$RO_FROM_DIR/$name.json" "$out"; else echo null >"$out"; fi
    return 0
  fi
  if ! http_get "$url" >"$out" 2>"$RO_WORK/.err"; then
    echo null >"$out"
    _ro_gap "$name: GET $url failed: $(_ro_err_text)"
  fi
}

# collect_http_text NAME URL (required HTTP capture of a text body, e.g. /metrics)
collect_http_text() {
  local name="$1" url="$2"
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    [ -f "$RO_FROM_DIR/$name.json" ] || ro_die 2 "replay: required capture $name.json is missing in $RO_FROM_DIR"
    cp "$RO_FROM_DIR/$name.json" "$out"
    return 0
  fi
  if ! http_get "$url" >"$RO_WORK/.body" 2>"$RO_WORK/.err"; then
    ro_die 2 "GET $url failed: $(_ro_err_text)"
  fi
  jq -Rs . "$RO_WORK/.body" >"$out"
}

# collect_files NAME PATH... -> NAME.json = [{path: basename, docs: [...]}] from
# local YAML (multi-document allowed; needs mikefarah yq v4) or JSON files.
collect_files() {
  local name="$1"
  shift
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json" f
  if [ -n "$RO_FROM_DIR" ]; then
    [ -f "$RO_FROM_DIR/$name.json" ] || ro_die 2 "replay: required capture $name.json is missing in $RO_FROM_DIR"
    cp "$RO_FROM_DIR/$name.json" "$out"
    return 0
  fi
  [ $# -gt 0 ] || ro_usage_error "no input files given"
  echo '[]' >"$out"
  for f in "$@"; do
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then ro_die 2 "cannot read input file: $f"; fi
    case "$f" in
      *.yaml | *.yml)
        _ro_require_yq
        if ! yq -o=json -I=0 '.' "$f" >"$RO_WORK/.docs" 2>"$RO_WORK/.err"; then
          ro_die 2 "$f is not valid YAML: $(_ro_err_text)"
        fi
        ;;
      *)
        if ! jq -c '.' "$f" >"$RO_WORK/.docs" 2>"$RO_WORK/.err"; then
          ro_die 2 "$f is not valid JSON: $(_ro_err_text)"
        fi
        ;;
    esac
    jq -s --arg p "${f##*/}" --slurpfile acc "$out" '$acc[0] + [{path: $p, docs: .}]' "$RO_WORK/.docs" >"$RO_WORK/.acc"
    mv "$RO_WORK/.acc" "$out"
  done
}

# collect_text NAME PATH -> NAME.json = the file content as one JSON string.
collect_text() {
  local name="$1" path="$2"
  _ro_valid_name "$name"
  local out="$RO_WORK/$name.json"
  if [ -n "$RO_FROM_DIR" ]; then
    [ -f "$RO_FROM_DIR/$name.json" ] || ro_die 2 "replay: required capture $name.json is missing in $RO_FROM_DIR"
    cp "$RO_FROM_DIR/$name.json" "$out"
    return 0
  fi
  if [ ! -f "$path" ] || [ ! -r "$path" ]; then ro_die 2 "cannot read input file: $path"; fi
  jq -Rs . "$path" >"$out"
}

# ro_default NAME JSON -> create $RO_WORK/NAME.json with JSON if it does not exist.
ro_default() {
  _ro_valid_name "$1"
  [ -f "$RO_WORK/$1.json" ] || printf '%s\n' "$2" >"$RO_WORK/$1.json"
}

# ------------------------------------------------------------- report ----

_ro_save_captures() {
  [ -n "$RO_SAVE_DIR" ] || return 0
  mkdir -p "$RO_SAVE_DIR" || ro_die 2 "cannot create $RO_SAVE_DIR"
  local f
  for f in "$RO_WORK"/*.json; do
    [ -e "$f" ] || continue
    jq -L "$RO_DIR" --arg captured_at "$RO_NOW" --arg epoch "$RO_FIXED_EPOCH" \
      'include "_sanitize"; sanitize($captured_at; $epoch)' "$f" >"$RO_SAVE_DIR/$(basename "$f")"
  done
  sed -E 's/([0-9]{1,3}\.){3}([0-9]{1,3})/192.0.2.\2/g' "$RO_WORK/_gaps.txt" >"$RO_SAVE_DIR/_gaps.txt"
  jq -n --arg epoch "$RO_FIXED_EPOCH" --arg tool "$RO_TOOL" --arg version "$RO_PACK_VERSION" \
    '{captured_at: $epoch, context: "redacted-context", tool: $tool, version: $version, synthetic: false}' \
    >"$RO_SAVE_DIR/meta.json"
  printf '%s: saved sanitized captures to %s (review them before sharing)\n' "$RO_PROG" "$RO_SAVE_DIR" >&2
}

# ro_report JQFILE -> run the analysis over every capture, print Markdown (or
# JSON with --json), save captures if requested, and exit 1 if any finding has
# a severity other than info, else 0.
ro_report() {
  local jqfile="$1" f n replay=false
  local -a args
  args=()
  for f in "$RO_WORK"/*.json; do
    [ -e "$f" ] || continue
    n=$(basename "$f" .json)
    args+=(--slurpfile "$n" "$f")
  done
  if [ -n "$RO_FROM_DIR" ]; then replay=true; fi
  if ! jq -n -L "$RO_DIR" --arg now "$RO_NOW" --arg scope "$RO_SCOPE" \
    ${args[@]+"${args[@]}"} -f "$jqfile" >"$RO_WORK/.analysis" 2>"$RO_WORK/.err"; then
    ro_die 2 "analysis failed: $(_ro_err_text)"
  fi
  jq --arg tool "$RO_TOOL" --arg version "$RO_PACK_VERSION" --arg context "$RO_CONTEXT_NAME" \
    --arg scope "$RO_SCOPE" --arg now "$RO_NOW" --argjson replay "$replay" \
    --rawfile gaps "$RO_WORK/_gaps.txt" '
    {tool: $tool, title: (.title // $tool), version: $version, context: $context,
     scope: $scope, generated_at: $now, replay: $replay,
     findings: (.findings // []), notes: (.notes // []),
     gaps: ((.gaps // []) + ($gaps | split("\n") | map(select(length > 0))))}' \
    "$RO_WORK/.analysis" >"$RO_WORK/.report"
  _ro_save_captures
  if [ "$RO_JSON" = 1 ]; then
    cat "$RO_WORK/.report"
  else
    jq -r -L "$RO_DIR" 'include "_render"; render_markdown' "$RO_WORK/.report"
  fi
  if jq -e '[.findings[] | select(.severity != "info")] | length > 0' "$RO_WORK/.report" >/dev/null; then
    exit 1
  fi
  exit 0
}
