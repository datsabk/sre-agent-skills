#!/usr/bin/env bash
# wait.sh - block until the k8s-oom-forensics scenario reached the states its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"
wait_for_pod sre-oom app=mem-hog '.status.containerStatuses[0].lastState.terminated.reason == "OOMKilled"'
wait_for_pod sre-oom app=steady '.status.containerStatuses[0].ready == true'
wait_for_metrics sre-oom steady
