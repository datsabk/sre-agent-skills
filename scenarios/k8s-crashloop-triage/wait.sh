#!/usr/bin/env bash
# wait.sh - block until the k8s-crashloop-triage scenario reached the states its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"
wait_for_pod sre-crashloop app=cmd-not-found '.status.containerStatuses[0].lastState.terminated.exitCode == 127'
wait_for_pod sre-crashloop app=liveness-fail '.status.containerStatuses[0].lastState.terminated.exitCode == 137'
wait_for_pod sre-crashloop app=exit-zero '(.status.containerStatuses[0].restartCount // 0) >= 1'
wait_for_pod sre-crashloop app=image-missing '(.status.containerStatuses[0].state.waiting.reason // "") | test("ImagePullBackOff|ErrImagePull")'
wait_for_pod sre-crashloop app=config-missing '.status.containerStatuses[0].state.waiting.reason == "CreateContainerConfigError"'
