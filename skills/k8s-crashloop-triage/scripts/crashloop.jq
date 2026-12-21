# crashloop.jq - classify why pods crash-loop, restart or fail to start.
# Inputs (from crashloop-triage.sh via ro_report): $pods, $events, $logs, $now.
# Output: {title, findings, notes} (common report schema, see _render.jq).
include "_k8s";

def probe_desc:
  if . == null then "none"
  else
    (if .httpGet then "httpGet \(.httpGet.path // "/") port \(.httpGet.port)"
     elif .tcpSocket then "tcpSocket port \(.tcpSocket.port)"
     elif .exec then "exec \(.exec.command | join(" "))"
     elif .grpc then "grpc port \(.grpc.port)"
     else "unknown" end)
    + " initialDelaySeconds=\(.initialDelaySeconds // 0) periodSeconds=\(.periodSeconds // 10) timeoutSeconds=\(.timeoutSeconds // 1) failureThreshold=\(.failureThreshold // 3)"
  end;

# kubectl prints this instead of logs when a previous container is gone; not log content.
def clean_log:
  if type == "string" and test("^unable to retrieve container logs|previous terminated container .* not found") then null else . end;

def pull_cause:
  if test("may require authorization"; "i") then {cause: "the repository does not exist or requires authentication", fix: "Check the image name, then whether the registry needs credentials (imagePullSecrets on the pod or its ServiceAccount; names only)."}
  elif test("not found|manifest unknown|NotFound"; "i") then {cause: "the image or tag does not exist", fix: "Check the image name and tag and confirm the tag was pushed to the registry."}
  elif test("unauthorized|authentication required|denied|forbidden|no basic auth credentials|401|403"; "i") then {cause: "the registry rejected the credentials", fix: "Check imagePullSecrets on the pod or its ServiceAccount (names only) and that the credential is valid for this repository."}
  elif test("toomanyrequests|rate limit|429"; "i") then {cause: "the registry is rate-limiting pulls", fix: "Authenticate pulls or use a pull-through cache or mirror, then retry."}
  elif test("no match for platform|exec format"; "i") then {cause: "the image has no variant for the node's CPU architecture", fix: "Publish a multi-arch image or pin scheduling with nodeSelector kubernetes.io/arch."}
  elif test("i/o timeout|dial tcp|no such host|connection refused|TLS handshake|x509"; "i") then {cause: "the registry is unreachable from the node", fix: "Check node egress, DNS, proxy and TLS trust for the registry host."}
  else {cause: "the pull failed for an unclassified reason", fix: "Read the full event message in the evidence."}
  end;

def config_error($msg):
  if ($msg | test("runAsNonRoot")) then
    {id: "crashloop.run_as_non_root", title: "Container is blocked by runAsNonRoot: the image runs as root or a non-numeric user",
     next: ["Set securityContext.runAsUser to a numeric non-root UID the image supports, or rebuild the image with a numeric non-root USER."]}
  elif ($msg | test("couldn't find key")) then
    {id: "crashloop.config_error", title: "Container cannot be created: \($msg | sub("^Error: "; ""))",
     next: ["Add the missing key to the referenced ConfigMap/Secret or fix the key name in the pod spec (compare key names only; never print Secret values)."]}
  elif ($msg | test("(configmap|secret) \"[^\"]+\" not found"; "i")) then
    {id: "crashloop.config_error", title: "Container cannot be created: \($msg | sub("^Error: "; ""))",
     next: ["Create the referenced object in this namespace or fix its name in the pod spec; mark the reference optional only if the app tolerates it."]}
  else
    {id: "crashloop.config_error", title: "Container configuration is invalid",
     next: ["Read the message in the evidence and fix the referenced configuration."]}
  end;

def termination($c; $term; $cevs; $ns):
  ($term.exitCode // null) as $code
  | ($term.reason // "") as $reason
  | ($cevs | map(select(.reason == "Unhealthy" and ((.message // "") | startswith("Liveness probe failed"))))) as $liveness
  | ($cevs | map(select(.reason == "Unhealthy" and ((.message // "") | startswith("Startup probe failed"))))) as $startup
  | "kubectl logs \($c.pod) -n \($ns) -c \($c.name) --previous --tail=100" as $logcmd
  | if $reason == "OOMKilled" then
      {id: "crashloop.oom_killed", sev: "high", title: "Container is killed for exceeding its memory limit (OOMKilled)",
       next: ["Run the k8s-oom-forensics skill to compare the limit with the working set, runtime heap settings and node pressure."], route: "k8s-oom-forensics"}
    elif $reason == "StartError" or $reason == "ContainerCannotRun" then
      {id: "crashloop.start_error", sev: "high", title: "Container runtime cannot start the process (\($reason))",
       next: ["Check that the entrypoint in command/args exists in the image, is executable, and matches the node architecture."], route: null}
    elif $code == 0 then
      {id: "crashloop.exit_zero", sev: "medium", title: "Main process exits successfully, so the container restarts in a loop",
       next: ["The main process must stay in the foreground; check for daemonizing flags or a one-shot command.", "Run one-shot work as a Job or CronJob instead of a Deployment."], route: null}
    elif ($code == 137 or $code == 143) and ($liveness | length) > 0 then
      {id: "crashloop.liveness_kill", sev: "high", title: "Container is killed after failing its liveness probe",
       extra: ["Liveness probe: \($c.spec.livenessProbe | probe_desc)", "Latest probe failure: \($liveness | max_by(event_time) | .message) (x\($liveness | map(event_count) | add))"],
       next: ["If the app is slow to start, add a startupProbe instead of raising initialDelaySeconds.", "Make the liveness endpoint check only the process itself, not downstream dependencies.", "Read the logs before each kill: \($logcmd)"], route: null}
    elif ($code == 137 or $code == 143) and ($startup | length) > 0 then
      {id: "crashloop.startup_probe_kill", sev: "high", title: "Container is killed because its startup probe never succeeded",
       extra: ["Startup probe: \($c.spec.startupProbe | probe_desc)", "Latest probe failure: \($startup | max_by(event_time) | .message)"],
       next: ["Make failureThreshold x periodSeconds cover the real worst-case start time.", "Read the logs: \($logcmd)"], route: null}
    elif $code == 137 then
      {id: "crashloop.sigkill", sev: "high", title: "Container was SIGKILLed (exit 137) but not by the OOM killer",
       next: ["Look for evictions, preemption or manual kills in namespace and node events.", "Check that terminationGracePeriodSeconds is long enough for a clean shutdown."], route: null}
    elif $code == 143 then
      {id: "crashloop.sigterm", sev: "medium", title: "Container exited after SIGTERM (exit 143)",
       next: ["Check events for probe kills, evictions or rollouts that sent SIGTERM.", "Read the logs: \($logcmd)"], route: null}
    elif $code == 127 then
      {id: "crashloop.command_not_found", sev: "high", title: "Shell cannot find the container command (exit 127)",
       extra: ["Command: \(($c.spec.command // []) + ($c.spec.args // []) | join(" "))", "Image: \($c.spec.image // "unknown")"],
       next: ["Compare command/args with the binaries that exist in the image (a new or slimmer base image may lack them).", "Confirm the image tag is the one you expect: kubectl get pod \($c.pod) -n \($ns) -o jsonpath='{.spec.containers[*].image}'"], route: null}
    elif $code == 126 then
      {id: "crashloop.not_executable", sev: "high", title: "Container command exists but cannot be executed (exit 126)",
       next: ["Check the file's execute permission in the image and its shebang line, and that the image matches the node architecture."], route: null}
    elif $code == 139 then
      {id: "crashloop.segfault", sev: "high", title: "Process crashed with a segmentation fault (exit 139)",
       next: ["Check native libraries and the image architecture; read the logs: \($logcmd)"], route: null}
    else
      {id: "crashloop.app_error", sev: "high", title: "Application exits with an error (exit \($code))",
       next: ["Read the log excerpt; then the full previous logs: \($logcmd)", "Look for missing configuration, unreachable dependencies or failed migrations in the excerpt."], route: null}
    end
  | . as $k
  | ((if ($term.startedAt != null and $term.finishedAt != null) then (($term.finishedAt | ts_epoch) - ($term.startedAt | ts_epoch)) else null end)) as $ran
  | {id: $k.id, severity: $k.sev, title: $k.title, route_to: $k.route, next_steps: $k.next,
     evidence: ([
       "State: \($c.status.state // {} | keys | first // "unknown")\(if $c.status.state.waiting.reason then " (\($c.status.state.waiting.reason))" else "" end), restarts: \($c.status.restartCount // 0)",
       "Last termination: reason=\($reason) exitCode=\($code)" + (if $term.finishedAt then ", \($term.finishedAt | age($now) | human_duration) ago" else "" end),
       (if $ran != null then "Ran for \($ran | human_duration) before exiting" + (if $ran < 10 and $code != 0 then " (fails during startup)" else "" end) else empty end),
       (if ($term.message // "") != "" then "Termination message: \($term.message | .[0:300])" else empty end)
     ] + ($k.extra // []))};

def waiting($c; $cevs; $ns):
  ($c.status.state.waiting.reason // "") as $wr
  | ($c.status.state.waiting.message // "") as $wm
  | ($cevs | map(select(.reason == "Failed" and ((.message // "") | startswith("Failed to pull image")))) | max_by(event_time) // null) as $pullev
  | if $wr == "ImagePullBackOff" or $wr == "ErrImagePull" then
      ((($pullev.message // $wm) | pull_cause)) as $pc
      | {id: "crashloop.image_pull", severity: "high", title: "Image cannot be pulled: \($pc.cause)", route_to: null,
         evidence: ["Image: \($c.spec.image // "unknown")", "State: \($wr)", (if $pullev then "Event (x\($pullev | event_count)): \($pullev.message | .[0:400])" else "Message: \($wm)" end)],
         next_steps: [$pc.fix, "See all events: kubectl describe pod \($c.pod) -n \($ns)"]}
    elif $wr == "InvalidImageName" then
      {id: "crashloop.invalid_image_name", severity: "high", title: "Image reference is not valid", route_to: null,
       evidence: ["Image: \($c.spec.image // "unknown")", "Message: \($wm)"],
       next_steps: ["Fix the image reference (registry/repository:tag or @sha256:digest, lowercase repository)."]}
    elif $wr == "CreateContainerConfigError" then
      config_error($wm) as $ce
      | {id: $ce.id, severity: "high", title: $ce.title, route_to: null,
         evidence: ["State: CreateContainerConfigError", "Message: \($wm)"], next_steps: $ce.next}
    elif $wr == "CreateContainerError" or $wr == "RunContainerError" then
      {id: "crashloop.container_create_error", severity: "high", title: "Container runtime cannot create or start the container (\($wr))", route_to: null,
       evidence: ["Message: \($wm | .[0:400])"],
       next_steps: [(if ($wm | test("no such file or directory|executable file not found"; "i")) then "The entrypoint or a mounted path does not exist in the image; check command/args and volume subPaths."
                     elif ($wm | test("permission denied"; "i")) then "The entrypoint is not executable or a mount is not readable by the container user."
                     elif ($wm | test("exec format error"; "i")) then "The binary does not match the node architecture, or a script lacks a shebang."
                     else "Read the message; then: kubectl describe pod \($c.pod) -n \($ns)" end)]}
    else empty
    end;

($pods[0] | items) as $allpods
| ($events[0] | items) as $evs
| ($logs[0] // {}) as $logmap
| [ $allpods[] as $p
    | $p.metadata.namespace as $ns
    | [$evs[] | events_for("Pod"; $ns; $p.metadata.name)] as $pevs
    | (
        # Pod-level conditions
        (if $p.status.reason == "Evicted" then
           {id: "crashloop.evicted", severity: "high", object: ($p | pod_ref), title: "Pod was evicted by the kubelet",
            evidence: ["Message: \($p.status.message // "n/a")"],
            next_steps: ["Evictions come from node pressure, not from the app crashing."],
            route_to: (if (($p.status.message // "") | test("memory")) then "k8s-oom-forensics" else "k8s-node-pressure" end), excerpt: null}
         elif $p.status.phase == "Pending" and ([($p.status.conditions // [])[] | select(.type == "PodScheduled" and .status == "False")] | length) > 0 then
           {id: "crashloop.unschedulable", severity: "medium", object: ($p | pod_ref), title: "Pod is not scheduled yet, so no container has started",
            evidence: [($p.status.conditions[] | select(.type == "PodScheduled") | "PodScheduled=False: \(.message // .reason // "")")],
            next_steps: ["Run the k8s-pending-pod-scheduling skill."], route_to: "k8s-pending-pod-scheduling", excerpt: null}
         else empty end),
        ([$pevs[] | select(.reason == "FailedMount")] | max_by(event_time) // null) as $mount
        | (if $mount != null and ([$p | container_views | select(.status.state.running)] | length) == 0 then
             {id: "crashloop.volume_mount_failed", severity: "high", object: ($p | pod_ref), title: "A volume cannot be mounted, so containers cannot start",
              evidence: ["Event (x\($mount | event_count)): \($mount.message | .[0:400])"],
              next_steps: ["Create the missing ConfigMap/Secret/PVC named in the message, or fix the volume reference."], route_to: null, excerpt: null}
           else empty end),
        # Container-level analysis
        ($p | container_views) as $c
        | "pod/\($ns)/\($c.pod) \(if $c.init then "init-container" else "container" end)/\($c.name)" as $obj
        | [$pevs[] | select((.involvedObject.fieldPath // "") | contains("{\($c.name)}"))] as $cevs
        | ($c.status.lastState.terminated // $c.status.state.terminated // null) as $term
        | ($c.status.state.waiting.reason // "") as $wr
        | (($logmap["\($c.pod)/\($c.name)/previous"] | clean_log) // ($logmap["\($c.pod)/\($c.name)/current"] | clean_log) // null | last_lines(8)) as $excerpt
        | (waiting($c; $cevs; $ns) | . + {object: $obj, excerpt: null}),
          (if $wr == "ImagePullBackOff" or $wr == "ErrImagePull" or $wr == "InvalidImageName" or $wr == "CreateContainerConfigError" or $wr == "CreateContainerError" or $wr == "RunContainerError" then empty
           elif $term == null then empty
           elif $c.init and ($term.exitCode // 1) == 0 then empty
           elif ($term.exitCode // 1) == 0 and ($p.spec.restartPolicy // "Always") != "Always" then empty
           elif $wr == "CrashLoopBackOff" or ($c.status.state.terminated != null) or ((($term.finishedAt // null) | age($now)) // 999999) < 3600 then
             termination($c; $term; $cevs; $ns) + {object: $obj, excerpt: $excerpt}
           else
             {id: "crashloop.restarted_previously", severity: "info", object: $obj,
              title: "Container restarted \($c.status.restartCount // 0) time(s); it is healthy now",
              evidence: ["Last termination: reason=\($term.reason // "") exitCode=\($term.exitCode // "n/a"), \($term.finishedAt | age($now) | human_duration) ago"],
              next_steps: [], route_to: null, excerpt: null}
           end),
          ([$cevs[] | select(.reason == "Unhealthy" and ((.message // "") | startswith("Readiness probe failed")))] as $ready
           | if ($ready | length) > 0 and $c.status.state.running != null and ($c.status.ready | not) then
               {id: "crashloop.readiness_failing", severity: "medium", object: $obj, title: "Container is running but failing its readiness probe",
                evidence: ["Readiness probe: \($c.spec.readinessProbe | probe_desc)", "Latest failure: \($ready | max_by(event_time) | .message) (x\($ready | map(event_count) | add))"],
                next_steps: ["A failing readiness probe removes the pod from Service endpoints; if it depends on another service, run k8s-service-connectivity."],
                route_to: "k8s-service-connectivity", excerpt: null}
             else empty end)
      )
  ]
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: (.excerpt // null)}) as $findings
| {
    title: "CrashLoop triage",
    findings: $findings,
    notes: [
      "Scanned \($allpods | length) pod(s) and \([$allpods[] | container_views] | length) container(s); \($findings | map(select(.severity != "info")) | map(.object) | unique | length) need attention."
    ]
  }
