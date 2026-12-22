#!/usr/bin/env bats
# Tests for the shared jq modules and the ro_report pipeline.
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
}

jqk() { run --separate-stderr jq -nr -L "$REPO_ROOT/lib" "include \"_k8s\"; $1"; }

@test "mem_bytes parses binary, decimal and plain quantities" {
  jqk '["256Mi","1Gi","1.5Gi","500M","1G","128974848","123456Ki","100m", null, "bogus"] | map(mem_bytes) | map(tostring) | join(",")'
  [ "$status" -eq 0 ]
  [ "$output" = "268435456,1073741824,1610612736,500000000,1000000000,128974848,126418944,0.1,null,null" ]
}

@test "human_bytes and human_duration produce compact strings" {
  jqk '[268435456, 1610612736, 2048, 512] | map(human_bytes) | join(",")'
  [ "$output" = "256Mi,1.5Gi,2Ki,512B" ]
  jqk '[5, 200, 3725, 93784] | map(human_duration) | join(",")'
  [ "$output" = "5s,3m20s,1h2m,1d2h" ]
}

@test "items normalizes Lists, single objects, arrays and null" {
  jqk '[({items:[1,2]}|items|length), ({kind:"Pod"}|items|length), ([1]|items|length), (null|items|length)] | map(tostring) | join(",")'
  [ "$output" = "2,1,1,0" ]
}

@test "ts_epoch and age handle fractional seconds" {
  jqk '"2026-01-01T11:59:00.123456Z" | age("2026-01-01T12:00:00Z")'
  [ "$output" = "60" ]
}

@test "pct returns an integer percentage or null" {
  jqk '[pct(241; 256), pct(1; 0), pct(null; 10)] | map(tostring) | join(",")'
  [ "$output" = "94,null,null" ]
}

@test "container_views joins status with spec for init and app containers" {
  jqk '{metadata:{name:"p",namespace:"shop"},spec:{initContainers:[{name:"i",image:"x"}],containers:[{name:"c",image:"y"}]},status:{initContainerStatuses:[{name:"i"}],containerStatuses:[{name:"c"}]}} | [container_views | "\(.init):\(.name):\(.spec.image)"] | join(",")'
  [ "$output" = "true:i:x,false:c:y" ]
}

@test "owner_workload maps a ReplicaSet owner to its Deployment" {
  jqk '{metadata:{labels:{"pod-template-hash":"7c9d8b6f5"},ownerReferences:[{kind:"ReplicaSet",name:"web-7c9d8b6f5",controller:true}]}} | owner_workload | "\(.kind)/\(.name)"'
  [ "$output" = "Deployment/web" ]
  jqk '{metadata:{ownerReferences:[{kind:"StatefulSet",name:"db",controller:true}]}} | owner_workload | "\(.kind)/\(.name)"'
  [ "$output" = "StatefulSet/db" ]
  jqk '{metadata:{}} | owner_workload'
  [ "$output" = "null" ]
}

@test "last_lines keeps the last non-blank lines" {
  jqk '"a\n\nb\nc\n" | last_lines(2)'
  [ "$output" = $'b\nc' ]
}

@test "render_markdown renders findings, notes and gaps" {
  report='{"tool":"t","title":"Demo","version":"0.1.0","context":"kind-x","scope":"namespace shop","generated_at":"2026-01-01T12:00:00Z","replay":true,
    "findings":[{"id":"demo.low","severity":"low","object":"pod/shop/b","title":"Low thing","evidence":["e1"],"next_steps":[],"route_to":null,"excerpt":null},
                {"id":"demo.high","severity":"high","object":"pod/shop/a","title":"High | thing","evidence":["e2"],"next_steps":["n1"],"route_to":"other-skill","excerpt":"line1\nline2"}],
    "notes":["note1"],"gaps":["gap1"]}'
  run --separate-stderr jq -r -L "$REPO_ROOT/lib" 'include "_render"; render_markdown' <<<"$report"
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Demo"* ]]
  [[ "$output" == *"**2 problem(s) found.**"* ]]
  [[ "$output" == *"| 1 | high | pod/shop/a | High \| thing |"* ]]
  [[ "$output" == *"### 1. High | thing"* ]]
  [[ "$output" == *"Related skill: \`other-skill\`"* ]]
  [[ "$output" == *$'```text\nline1\nline2\n```'* ]]
  [[ "$output" == *"### Data gaps"* ]]
}

@test "render_markdown says when nothing was found" {
  run --separate-stderr jq -r -L "$REPO_ROOT/lib" 'include "_render"; render_markdown' <<<'{"title":"Demo","context":"c","scope":"s","generated_at":"t","replay":false,"findings":[],"notes":[],"gaps":[]}'
  [[ "$output" == *"**No problems found.**"* ]]
}

@test "sanitize strips volatile fields, rebases timestamps and masks IPs" {
  in='{"metadata":{"uid":"abc","resourceVersion":"9","managedFields":[1],"creationTimestamp":"2026-03-01T10:00:00Z","annotations":{"kubectl.kubernetes.io/last-applied-configuration":"{}","keep":"me"}},"status":{"podIP":"10.244.1.7","startTime":"2026-03-01T09:59:00.5Z"}}'
  run --separate-stderr jq -c -L "$REPO_ROOT/lib" --arg captured_at "2026-03-01T10:00:00Z" --arg epoch "2026-01-01T12:00:00Z" 'include "_sanitize"; sanitize($captured_at; $epoch)' <<<"$in"
  [ "$status" -eq 0 ]
  [ "$output" = '{"metadata":{"creationTimestamp":"2026-01-01T12:00:00Z","annotations":{"keep":"me"}},"status":{"podIP":"192.0.2.7","startTime":"2026-01-01T11:59:00Z"}}' ]
}

@test "ro_report wraps analysis output, prints Markdown and exits 1 on findings" {
  work="$BATS_TEST_TMPDIR"
  printf '%s\n' '{"title":"Demo","findings":[{"id":"x.y","severity":"medium","object":"o","title":"T","evidence":[],"next_steps":[],"route_to":null,"excerpt":null}],"notes":[]}' >"$work/analysis.jq"
  run --separate-stderr "$TEST_BASH" -c '
    set -euo pipefail
    RO_PROG=test RO_TOOL=demo
    . "$1"
    RO_DIR="$2"
    RO_WORK=$(mktemp -d)
    : >"$RO_WORK/_gaps.txt"
    echo "gap one" >>"$RO_WORK/_gaps.txt"
    RO_NOW=2026-01-01T12:00:00Z RO_CONTEXT_NAME=kind-x RO_SCOPE="namespace shop"
    RO_JSON=1
    ro_report "$3"' _ "$REPO_ROOT/lib/_ro.sh" "$REPO_ROOT/lib" "$work/analysis.jq"
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '.tool == "demo" and .title == "Demo" and .context == "kind-x" and .generated_at == "2026-01-01T12:00:00Z" and .replay == false and .gaps == ["gap one"] and (.findings | length) == 1'
}

@test "ro_report exits 0 when only info findings exist" {
  printf '%s\n' '{"title":"Demo","findings":[{"id":"x.i","severity":"info","object":"o","title":"T","evidence":[],"next_steps":[],"route_to":null,"excerpt":null}]}' >"$BATS_TEST_TMPDIR/info.jq"
  run --separate-stderr "$TEST_BASH" -c '
    set -euo pipefail
    RO_PROG=test RO_TOOL=demo
    . "$1"
    RO_DIR="$2"; RO_WORK=$(mktemp -d); : >"$RO_WORK/_gaps.txt"
    RO_NOW=2026-01-01T12:00:00Z RO_CONTEXT_NAME=c
    ro_report "$3"' _ "$REPO_ROOT/lib/_ro.sh" "$REPO_ROOT/lib" "$BATS_TEST_TMPDIR/info.jq"
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Demo"* ]]
}

@test "ro_report --save-dir writes sanitized captures and meta.json" {
  printf '%s\n' '{"title":"Demo","findings":[]}' >"$BATS_TEST_TMPDIR/empty.jq"
  run --separate-stderr "$TEST_BASH" -c '
    set -euo pipefail
    RO_PROG=test RO_TOOL=demo
    . "$1"
    RO_DIR="$2"; RO_WORK=$(mktemp -d); : >"$RO_WORK/_gaps.txt"
    echo "{\"metadata\":{\"uid\":\"u1\",\"name\":\"p\"}}" >"$RO_WORK/pods.json"
    RO_NOW=2026-05-05T05:05:05Z RO_CONTEXT_NAME=c RO_SAVE_DIR="$3"
    ro_report "$4"' _ "$REPO_ROOT/lib/_ro.sh" "$REPO_ROOT/lib" "$BATS_TEST_TMPDIR/saved" "$BATS_TEST_TMPDIR/empty.jq"
  [ "$status" -eq 0 ]
  [ "$(jq -c . "$BATS_TEST_TMPDIR/saved/pods.json")" = '{"metadata":{"name":"p"}}' ]
  jq -e '.captured_at == "2026-01-01T12:00:00Z" and .context == "redacted-context" and .tool == "demo"' "$BATS_TEST_TMPDIR/saved/meta.json"
}

@test "cpu_milli and human_cpu" {
  jqk '["250m", "1", "1.5", "123456789n", "500u", null, "bogus"] | map(cpu_milli) | map(tostring) | join(",")'
  [ "$output" = "250,1000,1500,123.456789,0.5,null,null" ]
  jqk '[250, 1000, 1500, 4000] | map(human_cpu) | join(",")'
  [ "$output" = "250m,1,1.5,4" ]
}

@test "selector_matches implements matchLabels and every matchExpressions operator" {
  jqk '{app: "web", tier: "fe"} as $l | [
    ({matchLabels: {app: "web"}} | selector_matches($l)),
    ({matchLabels: {app: "api"}} | selector_matches($l)),
    ({} | selector_matches($l)),
    (null | selector_matches($l)),
    ({matchExpressions: [{key: "tier", operator: "In", values: ["fe", "be"]}]} | selector_matches($l)),
    ({matchExpressions: [{key: "tier", operator: "NotIn", values: ["fe"]}]} | selector_matches($l)),
    ({matchExpressions: [{key: "zone", operator: "NotIn", values: ["a"]}]} | selector_matches($l)),
    ({matchExpressions: [{key: "app", operator: "Exists"}]} | selector_matches($l)),
    ({matchExpressions: [{key: "app", operator: "DoesNotExist"}]} | selector_matches($l))
  ] | map(tostring) | join(",")'
  [ "$output" = "true,false,true,false,true,false,true,true,false" ]
}

@test "map_selector_matches treats an empty Service selector as matching nothing" {
  jqk '{app: "web"} as $l | [({app: "web"} | map_selector_matches($l)), ({app: "api"} | map_selector_matches($l)), ({} | map_selector_matches($l)), (null | map_selector_matches($l))] | map(tostring) | join(",")'
  [ "$output" = "true,false,false,false" ]
}

@test "pod_requests sums app containers and native sidecars, takes the max with init containers, adds overhead" {
  jqk '{spec: {containers: [{resources: {requests: {cpu: "250m", memory: "128Mi"}}}, {resources: {requests: {cpu: "250m"}}}],
          initContainers: [{resources: {requests: {cpu: "2", memory: "64Mi"}}}, {restartPolicy: "Always", resources: {requests: {cpu: "100m", memory: "32Mi"}}}],
          overhead: {cpu: "10m"}}} | pod_requests | "\(.cpu) \(.mem)"'
  [ "$output" = "2010 167772160" ]
}

@test "is_active_pod, node_condition and taint toleration" {
  jqk '[({status: {phase: "Running"}} | is_active_pod), ({status: {phase: "Succeeded"}} | is_active_pod)] | map(tostring) | join(",")'
  [ "$output" = "true,false" ]
  jqk '{status: {conditions: [{type: "Ready", status: "True"}, {type: "DiskPressure", status: "False"}]}} | node_condition("DiskPressure").status'
  [ "$output" = "False" ]
  jqk '{key: "dedicated", value: "gpu", effect: "NoSchedule"} as $t | [
    ($t | taint_tolerated([{key: "dedicated", operator: "Equal", value: "gpu", effect: "NoSchedule"}])),
    ($t | taint_tolerated([{key: "dedicated", operator: "Exists"}])),
    ($t | taint_tolerated([{operator: "Exists"}])),
    ($t | taint_tolerated([{key: "dedicated", value: "cpu"}])),
    ($t | taint_tolerated([{key: "dedicated", operator: "Exists", effect: "NoExecute"}])),
    ($t | taint_tolerated(null))
  ] | map(tostring) | join(",")'
  [ "$output" = "true,true,true,false,false,false" ]
}
