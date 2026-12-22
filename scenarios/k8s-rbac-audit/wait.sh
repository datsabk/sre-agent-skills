#!/usr/bin/env bash
# wait.sh - block until the k8s-rbac-audit scenario reached the state its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"
wait_for_pod sre-rbac app=uses-deployer '.status.phase == "Running" and .spec.serviceAccountName == "deployer"'
