#!/usr/bin/env bats
# Live test: the read-only guard refuses mutations against a real cluster.
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
}

@test "live: kro refuses to delete a namespace, and the namespace survives" {
  run --separate-stderr "$TEST_BASH" -c '. "$1"; kro delete namespace sre-crashloop' _ "$REPO_ROOT/lib/_ro.sh"
  [ "$status" -eq 3 ]
  kubectl get namespace sre-crashloop
}

@test "live: kro refuses to read Secrets" {
  run --separate-stderr "$TEST_BASH" -c '. "$1"; kro get secrets -A' _ "$REPO_ROOT/lib/_ro.sh"
  [ "$status" -eq 3 ]
}
