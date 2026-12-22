#!/usr/bin/env bash
# otelcol-lint.sh - static, read-only review of OpenTelemetry Collector
# configuration files. Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="otelcol-lint"
RO_NEEDS_KUBECTL=0
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: otelcol-lint.sh CONFIG.yaml [CONFIG.yaml...] [options]

Reviews OpenTelemetry Collector configuration: wiring errors, components used
with a signal they do not support, processor order, batching, queue and retry
settings, insecure TLS, bind addresses, deprecated or removed components and
tail sampling behind replicas. Several files are merged in order, like
repeated --config flags. An OpenTelemetryCollector resource (spec.config) is
also accepted. Reads files only; never contacts the cluster or the collector.

Options:
      --replicas N     Number of collector replicas running this config
                       (sharpens the tail-sampling check)
      --no-validate    Do not run `otelcol-contrib validate` even if installed
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture instead of the files
      --save-dir DIR   Also save sanitized captures to DIR (for bug reports)
  -h, --help           Show this help

Needs mikefarah yq v4 to read YAML. If otelcol-contrib or otelcol is on PATH,
its `validate` subcommand is run as an extra, authoritative check.

Exit codes: 0 no problems, 1 problems found, 2 usage or input error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
REPLICAS=""
VALIDATE=1
FILES=()
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --replicas)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      REPLICAS="$2"
      shift 2
      ;;
    --replicas=*)
      REPLICAS="${1#*=}"
      shift
      ;;
    --no-validate)
      VALIDATE=0
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done
case "$REPLICAS" in
  '') ;;
  *[!0-9]* | 0) ro_usage_error "--replicas must be a positive integer" ;;
esac
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ] || [ -n "$RO_CONTEXT" ]; then
  ro_usage_error "-n, -A and --context do not apply: this script reads configuration files only"
fi
if [ -z "$RO_FROM_DIR" ] && [ ${#FILES[@]} -eq 0 ]; then ro_usage_error "at least one CONFIG.yaml is required"; fi
ro_init

collect_files configs ${FILES[@]+"${FILES[@]}"}
if [ -z "$RO_FROM_DIR" ]; then
  # Mask credential-like values (API keys, header values, URL user info) in the
  # capture, so neither the report nor a --save-dir copy contains them.
  jq '
    def secret_key: test("pass(word|wd)?$|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|authorization|credential|bearer"; "i");
    def placeholder: test("^\\$\\{[^}]+\\}$");
    def mask:
      if type == "object" then
        with_entries(
          if (.key | secret_key) and (.value | type) == "string" and ((.value | placeholder) | not) then .value = "[REDACTED]"
          elif .key == "headers" and (.value | type) == "object" then
            .value |= with_entries(if (.value | type) == "string" and ((.value | placeholder) | not) then .value = "[REDACTED]" else . end)
          else .value |= mask
          end)
      elif type == "array" then map(mask)
      elif type == "string" then gsub("(?<s>[A-Za-z][A-Za-z0-9+.-]*://)[^/@\\s]+@"; "\(.s)[REDACTED]@")
      else .
      end;
    mask' "$RO_WORK/configs.json" >"$RO_WORK/.masked"
  mv "$RO_WORK/.masked" "$RO_WORK/configs.json"
fi
RO_SCOPE="config $(jq -r '[.[].path] | join(", ")' "$RO_WORK/configs.json")"

# Options travel with the capture so a replay reproduces the same analysis.
if [ -n "$RO_FROM_DIR" ] && [ -f "$RO_FROM_DIR/options.json" ]; then
  cp "$RO_FROM_DIR/options.json" "$RO_WORK/options.json"
else
  echo '{}' >"$RO_WORK/options.json"
fi
if [ -n "$REPLICAS" ]; then
  jq --argjson r "$REPLICAS" '. + {replicas: $r}' "$RO_WORK/options.json" >"$RO_WORK/.opt"
  mv "$RO_WORK/.opt" "$RO_WORK/options.json"
fi

# Upstream validation (live mode only): `validate` loads and checks the config
# without starting any component.
if [ -n "$RO_FROM_DIR" ]; then
  if [ -f "$RO_FROM_DIR/validate.json" ]; then cp "$RO_FROM_DIR/validate.json" "$RO_WORK/validate.json"; fi
elif [ "$VALIDATE" = 1 ]; then
  bin=""
  for b in otelcol-contrib otelcol; do
    if command -v "$b" >/dev/null 2>&1; then
      bin="$b"
      break
    fi
  done
  if [ -n "$bin" ]; then
    vargs=()
    for f in "${FILES[@]}"; do vargs+=(--config "$f"); done
    version=$("$bin" --version 2>/dev/null | head -1 | redact || true)
    code=0
    "$bin" validate "${vargs[@]}" >"$RO_WORK/.validate" 2>&1 || code=$?
    redact <"$RO_WORK/.validate" | tail -n 40 >"$RO_WORK/.validate.txt"
    jq -n --arg bin "$bin" --arg version "$version" --argjson code "$code" --rawfile out "$RO_WORK/.validate.txt" \
      '{binary: $bin, version: $version, exit_code: $code, output: $out}' >"$RO_WORK/validate.json"
  fi
fi
ro_default validate null

ro_report "$RO_DIR/otelcol-lint.jq"
