# Exit codes and container state reasons

## Exit codes

| Code | Signal | Usual meaning in Kubernetes |
|---|---|---|
| 0 | - | Process finished. Under `restartPolicy: Always` the container restarts anyway, which produces `CrashLoopBackOff` with reason `Completed`. |
| 1 | - | Generic application error. The logs say why. |
| 2 | - | Shell builtin misuse or invalid command-line arguments. |
| 126 | - | Command found but not executable: missing execute bit, wrong architecture, or a script without a shebang. |
| 127 | - | Command not found by the shell (`sh -c "foo"` where `foo` is not on `PATH`). |
| 128 | - | `StartError`/`ContainerCannotRun`: the runtime could not start the entrypoint at all. |
| 137 | SIGKILL (9) | With `reason: OOMKilled`, the memory limit was hit. Without it, the kubelet killed the container after a failed liveness/startup probe and an expired grace period, or something else sent SIGKILL. |
| 139 | SIGSEGV (11) | Segmentation fault in native code. |
| 143 | SIGTERM (15) | Graceful termination: probe failure, eviction, rollout or scale-down. |

Codes above 128 are `128 + signal number`. A process that traps a signal can exit with
any code, so always confirm with events and logs.

## Waiting reasons

| Reason | Meaning |
|---|---|
| `CrashLoopBackOff` | The container keeps exiting; the kubelet waits longer between restarts (up to 5 minutes). Look at `lastState.terminated`. |
| `ImagePullBackOff` / `ErrImagePull` | The image cannot be pulled; the pod's `Failed` events give the reason. |
| `InvalidImageName` | The image reference does not parse. |
| `CreateContainerConfigError` | A referenced ConfigMap, Secret or key is missing, or `runAsNonRoot` cannot be verified. |
| `CreateContainerError` | The runtime could not create the container (bad mount, name conflict, invalid spec). |
| `RunContainerError` | The runtime created the container but could not start the process. |
| `ContainerCreating` / `PodInitializing` | Normal while starting; if it lasts minutes, look for `FailedMount` or init container failures. |

## Image pull messages

| Message contains | Cause |
|---|---|
| `not found`, `manifest unknown` | Tag or repository does not exist |
| `may require authorization` | Repository missing or private |
| `unauthorized`, `denied`, `401`, `403` | Credentials rejected |
| `toomanyrequests`, `429` | Registry rate limit |
| `no match for platform` | No image for the node's CPU architecture |
| `i/o timeout`, `no such host`, `x509` | Network, DNS, proxy or TLS trust problem between node and registry |
