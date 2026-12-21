#!/usr/bin/env bats
# Tests for the opt-in Claude Code PreToolUse hook.
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  HOOK="$REPO_ROOT/extras/claude-code-hook/deny-mutating-kubectl.sh"
}

hook() {
  run --separate-stderr "$TEST_BASH" "$HOOK" <<<"$(jq -n --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}')"
}

@test "blocks state-changing kubectl and helm commands with exit 2" {
  for c in "kubectl delete pod web-1 -n shop" "kubectl -n shop scale deploy/web --replicas=0" "kubectl rollout restart deployment/web" \
    "kubectl exec -it web-1 -- sh" "helm upgrade web ./chart" "kubectl get pods -o name | xargs kubectl delete" "kubectl apply -f x.yaml && echo ok"; do
    hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$stderr" == *"HUMAN-RUN"* ]]
  done
}

@test "allows read-only commands" {
  for c in "kubectl get pods -n shop" "kubectl describe pod web-1" "kubectl auth can-i delete pods" "kubectl rollout status deployment/web" \
    "kubectl logs web-1 | grep delete" "kubectl get pods -l run=batch" "echo hello" "helm list -A"; do
    hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c"; return 1; }
  done
}

@test "ignores events without a command" {
  run --separate-stderr "$TEST_BASH" "$HOOK" <<<'{"tool_name":"Read","tool_input":{"file_path":"x"}}'
  [ "$status" -eq 0 ]
}
