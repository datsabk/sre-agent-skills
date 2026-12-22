#!/usr/bin/env bats
# Tests for lib/_ro.sh: the read-only guard, redaction, captures and report runner.
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  FAKEBIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$FAKEBIN"
  # Fake kubectl: echoes its argv; prints $FAKE_LOG for `logs`; fails when FAKE_FAIL=1.
  cat >"$FAKEBIN/kubectl" <<'EOF'
#!/usr/bin/env bash
if [ "${FAKE_FAIL:-0}" = 1 ]; then echo "Error from server (Forbidden): fake" >&2; exit 1; fi
if [ "$1" = "logs" ] && [ -n "${FAKE_LOG:-}" ]; then printf '%s\n' "$FAKE_LOG"; exit 0; fi
if [ -n "${FAKE_JSON:-}" ]; then printf '%s\n' "$FAKE_JSON"; exit 0; fi
printf 'kubectl'; printf ' %s' "$@"; printf '\n'
EOF
  # Fake curl: records argv to $BATS_TEST_TMPDIR/curl.args, prints {}.
  cat >"$FAKEBIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/curl.args"
for a in "$@"; do case "$a" in @*) cp "${a#@}" "$BATS_TEST_TMPDIR/curl.header" ;; esac; done
printf '{}\n'
EOF
  chmod +x "$FAKEBIN/kubectl" "$FAKEBIN/curl"
  export PATH="$FAKEBIN:$PATH" BATS_TEST_TMPDIR
}

# ro_eval CODE... -> source lib/_ro.sh in a fresh shell (RO_WORK preset) and eval CODE.
ro_eval() {
  run --separate-stderr "$TEST_BASH" -c '
    set -euo pipefail
    RO_PROG=test
    . "$1"
    RO_WORK=$(mktemp -d "$BATS_TEST_TMPDIR/work.XXXXXX")
    : >"$RO_WORK/_gaps.txt"
    shift
    eval "$*"' _ "$REPO_ROOT/lib/_ro.sh" "$@"
}

@test "kro passes read-only verbs through to kubectl" {
  ro_eval 'kro get pods -n shop -o json'
  [ "$status" -eq 0 ]
  [ "$output" = "kubectl get pods -n shop -o json" ]
}

@test "kro pins --context when RO_CONTEXT is set" {
  ro_eval 'RO_CONTEXT=kind-test; kro get nodes'
  [ "$status" -eq 0 ]
  [ "$output" = "kubectl --context kind-test get nodes" ]
}

@test "kro allows auth can-i, auth whoami, config current-context, cluster-info, top, events" {
  for cmd in "auth can-i list pods" "auth whoami" "config current-context" "cluster-info" "top pods -n shop" "events -n shop" "api-resources" "version"; do
    ro_eval "kro $cmd"
    [ "$status" -eq 0 ] || { echo "refused: $cmd -> $stderr"; return 1; }
  done
}

@test "kro refuses every mutating or interactive verb with exit 3" {
  for verb in delete apply create replace patch edit label annotate scale autoscale rollout set drain cordon uncordon taint exec debug attach cp port-forward proxy run expose certificate wait; do
    ro_eval "kro $verb something"
    [ "$status" -eq 3 ] || { echo "not refused: $verb (status $status)"; return 1; }
    [[ "$stderr" == *"refused"* ]]
  done
}

@test "kro refuses auth reconcile, config writes and cluster-info dump" {
  for cmd in "auth reconcile -f x.yaml" "config set-context foo" "config view" "config use-context foo" "cluster-info dump"; do
    ro_eval "kro $cmd"
    [ "$status" -eq 3 ] || { echo "not refused: $cmd"; return 1; }
  done
}

@test "kro refuses any access to Secrets" {
  for cmd in "get secrets -n shop" "get secret db -n shop" "describe secrets/db" "get pods,secrets -n shop" "get secrets.v1 -A" "get SECRETS" "get --raw /api/v1/namespaces/shop/secrets"; do
    ro_eval "kro $cmd"
    [ "$status" -eq 3 ] || { echo "not refused: $cmd"; return 1; }
    [[ "$stderr" == *"Secret"* || "$stderr" == *"raw path"* ]]
  done
}

@test "kro does not mistake label values containing 'secret' for the Secret resource" {
  ro_eval 'kro get pods -n shop -l app=secret-store'
  [ "$status" -eq 0 ]
}

@test "kro allowlists get --raw paths" {
  ro_eval 'kro get --raw /apis/metrics.k8s.io/v1beta1/namespaces/shop/pods'
  [ "$status" -eq 0 ]
  ro_eval 'kro get --raw=/readyz'
  [ "$status" -eq 0 ]
  for p in /api/v1/nodes/n1/proxy/stats/summary /apis/metrics.k8s.io/../../api/v1/pods /api/v1/namespaces/shop/pods/p/exec; do
    ro_eval "kro get --raw $p"
    [ "$status" -eq 3 ] || { echo "not refused raw: $p"; return 1; }
  done
}

@test "kro refuses impersonation, credentials and watch/follow flags" {
  for cmd in "get pods --as=admin" "get pods --as admin" "get pods --as-group=system:masters" "get pods --token=abc" "get pods -w" "get pods --watch" "logs p -f" "logs p --follow"; do
    ro_eval "kro $cmd"
    [ "$status" -eq 3 ] || { echo "not refused: $cmd"; return 1; }
  done
}

@test "kro logs appends a default --tail and enforces the maximum" {
  ro_eval 'kro logs web-1 -n shop -c app'
  [ "$status" -eq 0 ]
  [ "$output" = "kubectl logs web-1 -n shop -c app --tail=200" ]
  ro_eval 'kro logs web-1 --tail=50'
  [ "$output" = "kubectl logs web-1 --tail=50" ]
  ro_eval 'kro logs web-1 --tail=5000'
  [ "$status" -eq 3 ]
  ro_eval 'kro logs web-1 --tail=-1'
  [ "$status" -eq 3 ]
}

@test "kro logs output is redacted" {
  export FAKE_LOG='connecting with password=hunter2 to postgres://app:s3cret@db:5432/app'
  ro_eval 'kro logs web-1'
  [ "$status" -eq 0 ]
  [[ "$output" != *hunter2* ]]
  [[ "$output" != *s3cret* ]]
}

@test "kro refuses to run in replay mode" {
  ro_eval 'RO_FROM_DIR=/tmp; kro get pods'
  [ "$status" -eq 3 ]
}

@test "redact masks common credential shapes" {
  input='Authorization: Bearer abc.def-123
token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJl
dsn: postgres://app:hunter2@db:5432/app
key AKIAABCDEFGHIJKLMNOP here
DB_PASSWORD="s3cr3t"
{"password":"hunter2","user":"app"}
{\"api_key\":\"k-123\"}
-----BEGIN RSA PRIVATE KEY-----
MIIEowIBAAKCAQEA
-----END RSA PRIVATE KEY-----
passed: 10 tests
tokens_used: 5'
  run --separate-stderr "$TEST_BASH" -c '. "$1"; printf "%s\n" "$2" | redact' _ "$REPO_ROOT/lib/_ro.sh" "$input"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Authorization: Bearer [REDACTED]" ]
  [ "${lines[1]}" = "token=[REDACTED]" ]
  [ "${lines[2]}" = "dsn: postgres://[REDACTED]@db:5432/app" ]
  [ "${lines[3]}" = "key [REDACTED_AWS_KEY] here" ]
  [ "${lines[4]}" = 'DB_PASSWORD="[REDACTED]"' ]
  [ "${lines[5]}" = '{"password":"[REDACTED]","user":"app"}' ]
  [ "${lines[6]}" = '{\"api_key\":\"[REDACTED]\"}' ]
  [ "${lines[7]}" = "[REDACTED_PRIVATE_KEY]" ]
  [ "${lines[8]}" = "passed: 10 tests" ]
  [ "${lines[9]}" = "tokens_used: 5" ]
}

@test "http_get uses GET only, restricts protocols and refuses other schemes" {
  ro_eval 'http_get http://prometheus.example.com:9090/api/v1/status/tsdb'
  [ "$status" -eq 0 ]
  grep -qx -- '-X' "$BATS_TEST_TMPDIR/curl.args"
  grep -qx -- 'GET' "$BATS_TEST_TMPDIR/curl.args"
  grep -qx -- '=http,https' "$BATS_TEST_TMPDIR/curl.args"
  ro_eval 'http_get file:///etc/passwd'
  [ "$status" -eq 3 ]
  ro_eval 'http_get http://a.example.com -d x'
  [ "$status" -eq 3 ]
}

@test "http_get sends the bearer token from a header file, never in argv" {
  printf 'tok-123\n' >"$BATS_TEST_TMPDIR/token"
  ro_eval "RO_BEARER_TOKEN_FILE=$BATS_TEST_TMPDIR/token; http_get https://prom.example.com/api/v1/query"
  [ "$status" -eq 0 ]
  ! grep -q 'tok-123' "$BATS_TEST_TMPDIR/curl.args"
  grep -q 'Authorization: Bearer tok-123' "$BATS_TEST_TMPDIR/curl.header"
}

@test "ro_parse_common splits shared flags from skill flags" {
  ro_eval 'usage() { echo usage; }; ro_parse_common -n shop --context=kind-a -l app=web pod-1 --json --from-dir /tmp/x; printf "%s|%s|%s|%s|%s\n" "$RO_NS" "$RO_CONTEXT" "$RO_JSON" "$RO_FROM_DIR" "${RO_REST[*]}"'
  [ "$status" -eq 0 ]
  [ "$output" = "shop|kind-a|1|/tmp/x|-l app=web pod-1" ]
}

@test "ro_parse_common rejects a flag without a value (exit 2)" {
  ro_eval 'usage() { :; }; ro_parse_common -n'
  [ "$status" -eq 2 ]
}

@test "ro_init in replay mode takes the clock and context from meta.json" {
  d="$BATS_TEST_TMPDIR/cap"
  mkdir -p "$d"
  printf '{"captured_at":"2026-01-01T12:00:00Z","context":"kind-x"}\n' >"$d/meta.json"
  ro_eval "RO_FROM_DIR=$d; ro_init; echo \"\$RO_NOW \$RO_CONTEXT_NAME\""
  [ "$status" -eq 0 ]
  [ "$output" = "2026-01-01T12:00:00Z kind-x" ]
}

@test "collect copies required captures in replay mode and fails when missing" {
  d="$BATS_TEST_TMPDIR/cap"
  mkdir -p "$d"
  echo '{"items":[]}' >"$d/pods.json"
  ro_eval "RO_FROM_DIR=$d; collect pods get pods; cat \"\$RO_WORK/pods.json\""
  [ "$status" -eq 0 ]
  [ "$output" = '{"items":[]}' ]
  ro_eval "RO_FROM_DIR=$d; collect nodes get nodes"
  [ "$status" -eq 2 ]
}

@test "collect_opt records a data gap and writes null when kubectl fails" {
  export FAKE_FAIL=1
  ro_eval 'collect_opt metrics get --raw /apis/metrics.k8s.io/v1beta1/namespaces/shop/pods; cat "$RO_WORK/metrics.json"; cat "$RO_WORK/_gaps.txt"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "null" ]
  [[ "${lines[1]}" == "metrics: kubectl get --raw"*"Forbidden"* ]]
}

@test "collect exits 2 when a required live capture fails" {
  export FAKE_FAIL=1
  ro_eval 'collect pods get pods -n shop -o json'
  [ "$status" -eq 2 ]
}

@test "collect_append merges items from several calls into one List" {
  export FAKE_JSON='{"kind":"List","items":[{"n":1}]}'
  ro_eval 'collect_append node_pods get pods -A; collect_append node_pods get pods -A; jq -c ".items | length" "$RO_WORK/node_pods.json"'
  [ "$status" -eq 0 ]
  [ "$output" = "2" ]
}

@test "collect_logs stores redacted logs under a key" {
  export FAKE_LOG='boom password=abc'
  ro_eval 'collect_logs "web-1/app/previous" web-1 -c app --previous; jq -r ".[\"web-1/app/previous\"]" "$RO_WORK/logs.json"'
  [ "$status" -eq 0 ]
  [ "$output" = "boom password=[REDACTED]" ]
}

@test "ro_default creates a capture only when missing" {
  ro_eval 'echo "[1]" >"$RO_WORK/a.json"; ro_default a "{}"; ro_default b "{}"; cat "$RO_WORK/a.json" "$RO_WORK/b.json"'
  [ "$output" = $'[1]\n{}' ]
}

@test "ro_urlencode percent-encodes query strings" {
  ro_eval 'ro_urlencode "topk(5, count by (__name__) ({job=\"x\"}))"'
  [ "$output" = "topk%285%2C%20count%20by%20%28__name__%29%20%28%7Bjob%3D%22x%22%7D%29%29" ]
}

@test "ro_require fails with exit 2 and a hint when a command is missing" {
  ro_eval 'ro_require definitely-not-a-command "install it from example.com"'
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"example.com"* ]]
}

@test "collect_files reads YAML (multi-document) and JSON into one capture" {
  d="$BATS_TEST_TMPDIR/in"
  mkdir -p "$d"
  printf 'groups:\n  - name: a\n---\ngroups: []\n' >"$d/rules.yaml"
  printf '{"x": 1}\n' >"$d/conf.json"
  ro_eval "collect_files inputs $d/rules.yaml $d/conf.json; jq -c . \"\$RO_WORK/inputs.json\""
  [ "$status" -eq 0 ]
  [ "$output" = '[{"path":"rules.yaml","docs":[{"groups":[{"name":"a"}]},{"groups":[]}]},{"path":"conf.json","docs":[{"x":1}]}]' ]
}

@test "collect_files rejects unreadable and invalid files with exit 2" {
  ro_eval 'collect_files inputs /does/not/exist.yaml'
  [ "$status" -eq 2 ]
  printf '{bad json' >"$BATS_TEST_TMPDIR/bad.json"
  ro_eval "collect_files inputs $BATS_TEST_TMPDIR/bad.json"
  [ "$status" -eq 2 ]
}

@test "collect_files and collect_text replay from the capture directory" {
  d="$BATS_TEST_TMPDIR/cap"
  mkdir -p "$d"
  echo '[{"path":"r.yaml","docs":[]}]' >"$d/inputs.json"
  echo '"hello"' >"$d/doc.json"
  ro_eval "RO_FROM_DIR=$d; collect_files inputs ignored.yaml; collect_text doc ignored.md; jq -c . \"\$RO_WORK/inputs.json\" \"\$RO_WORK/doc.json\""
  [ "$status" -eq 0 ]
  [ "$output" = $'[{"path":"r.yaml","docs":[]}]\n"hello"' ]
}

@test "collect_text stores a file as one JSON string" {
  printf 'line one\nline "two"\n' >"$BATS_TEST_TMPDIR/pm.md"
  ro_eval "collect_text doc $BATS_TEST_TMPDIR/pm.md; jq -r . \"\$RO_WORK/doc.json\""
  [ "$status" -eq 0 ]
  [ "$output" = $'line one\nline "two"' ]
}

@test "collect_http_text stores the response body as a JSON string" {
  cat >"$FAKEBIN/curl" <<'FAKE'
#!/usr/bin/env bash
printf '# HELP x y\nx_total 3\n'
FAKE
  chmod +x "$FAKEBIN/curl"
  ro_eval 'collect_http_text metrics_raw http://collector.example.com:8888/metrics; jq -r . "$RO_WORK/metrics_raw.json"'
  [ "$status" -eq 0 ]
  [ "$output" = $'# HELP x y\nx_total 3' ]
}
