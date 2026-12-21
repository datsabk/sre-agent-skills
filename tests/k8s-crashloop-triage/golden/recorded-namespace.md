## CrashLoop triage

Context: `redacted-context` · Scope: namespace sre-crashloop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**5 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/sre-crashloop/cmd-not-found-7dc6f5d58d-hwwh7 container/app | Shell cannot find the container command (exit 127) |
| 2 | high | pod/sre-crashloop/config-missing-6869d946dc-6qmvt container/app | Container cannot be created: configmap "checkout-config" not found |
| 3 | high | pod/sre-crashloop/image-missing-7d86f864cc-mg8tc container/worker | Image cannot be pulled: the image or tag does not exist |
| 4 | high | pod/sre-crashloop/liveness-fail-588d5748b8-8pmdm container/app | Container is killed after failing its liveness probe |
| 5 | medium | pod/sre-crashloop/exit-zero-6bfd48c898-v6756 container/migrate | Main process exits successfully, so the container restarts in a loop |

### 1. Shell cannot find the container command (exit 127)

- **Severity:** high
- **Object:** `pod/sre-crashloop/cmd-not-found-7dc6f5d58d-hwwh7 container/app`
- **Finding id:** `crashloop.command_not_found`

Evidence:

- State: terminated, restarts: 2
- Last termination: reason=Error exitCode=127, 19s ago
- Ran for 0s before exiting (fails during startup)
- Command: sh -c start-server --port 8080
- Image: mirror.gcr.io/library/busybox:1.37

Log excerpt (redacted):

```text
sh: start-server: not found
```

Next steps (read-only unless marked HUMAN-RUN):

- Compare command/args with the binaries that exist in the image (a new or slimmer base image may lack them).
- Confirm the image tag is the one you expect: kubectl get pod cmd-not-found-7dc6f5d58d-hwwh7 -n sre-crashloop -o jsonpath='{.spec.containers[*].image}'

### 2. Container cannot be created: configmap "checkout-config" not found

- **Severity:** high
- **Object:** `pod/sre-crashloop/config-missing-6869d946dc-6qmvt container/app`
- **Finding id:** `crashloop.config_error`

Evidence:

- State: CreateContainerConfigError
- Message: configmap "checkout-config" not found

Next steps (read-only unless marked HUMAN-RUN):

- Create the referenced object in this namespace or fix its name in the pod spec; mark the reference optional only if the app tolerates it.

### 3. Image cannot be pulled: the image or tag does not exist

- **Severity:** high
- **Object:** `pod/sre-crashloop/image-missing-7d86f864cc-mg8tc container/worker`
- **Finding id:** `crashloop.image_pull`

Evidence:

- Image: mirror.gcr.io/library/busybox:0.0.0-does-not-exist
- State: ImagePullBackOff
- Event (x2): Failed to pull image "mirror.gcr.io/library/busybox:0.0.0-does-not-exist": rpc error: code = NotFound desc = failed to pull and unpack image "mirror.gcr.io/library/busybox:0.0.0-does-not-exist": failed to resolve reference "mirror.gcr.io/library/busybox:0.0.0-does-not-exist": mirror.gcr.io/library/busybox:0.0.0-does-not-exist: not found

Next steps (read-only unless marked HUMAN-RUN):

- Check the image name and tag and confirm the tag was pushed to the registry.
- See all events: kubectl describe pod image-missing-7d86f864cc-mg8tc -n sre-crashloop

### 4. Container is killed after failing its liveness probe

- **Severity:** high
- **Object:** `pod/sre-crashloop/liveness-fail-588d5748b8-8pmdm container/app`
- **Finding id:** `crashloop.liveness_kill`

Evidence:

- State: waiting (CrashLoopBackOff), restarts: 2
- Last termination: reason=Error exitCode=137, 6s ago
- Ran for 4s before exiting (fails during startup)
- Liveness probe: exec cat /tmp/healthy initialDelaySeconds=2 periodSeconds=2 timeoutSeconds=1 failureThreshold=1
- Latest probe failure: Liveness probe failed: cat: can't open '/tmp/healthy': No such file or directory
 (x3)

Next steps (read-only unless marked HUMAN-RUN):

- If the app is slow to start, add a startupProbe instead of raising initialDelaySeconds.
- Make the liveness endpoint check only the process itself, not downstream dependencies.
- Read the logs before each kill: kubectl logs liveness-fail-588d5748b8-8pmdm -n sre-crashloop -c app --previous --tail=100

### 5. Main process exits successfully, so the container restarts in a loop

- **Severity:** medium
- **Object:** `pod/sre-crashloop/exit-zero-6bfd48c898-v6756 container/migrate`
- **Finding id:** `crashloop.exit_zero`

Evidence:

- State: terminated, restarts: 2
- Last termination: reason=Completed exitCode=0, 19s ago
- Ran for 0s before exiting

Log excerpt (redacted):

```text
migrations applied
```

Next steps (read-only unless marked HUMAN-RUN):

- The main process must stay in the foreground; check for daemonizing flags or a one-shot command.
- Run one-shot work as a Job or CronJob instead of a Deployment.

### Notes

- Scanned 5 pod(s) and 5 container(s); 5 need attention.
