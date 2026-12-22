# oom.jq - explain OOM kills, memory evictions and memory risk for pods.
# Inputs (from oom-forensics.sh via ro_report): $pods, $events, $nodes,
# $node_pods, $node_events, $metrics, $now. Output: {title, findings, notes}.
include "_k8s";

# Space-joined values of the named env vars of a container (literal values only).
def opt_env($c; $names):
  [($c.spec.env // [])[] | select(.name as $n | ($names | index($n)) != null) | .value // empty] | join(" ");

def jvm_heap($opts):
  if $opts == "" then null
  else
    {xmx: (($opts | capture("-Xmx(?<n>[0-9]+)(?<u>[kKmMgG]?)")) // null
           | if . == null then null
             else (.n | tonumber) * ({"": 1, "k": 1024, "K": 1024, "m": 1048576, "M": 1048576, "g": 1073741824, "G": 1073741824}[.u // ""])
             end),
     ram_pct: (($opts | capture("MaxRAMPercentage=(?<p>[0-9.]+)")) // null
               | if . == null then null else (.p | tonumber) end)}
  end;

def node_heap($opts):
  if $opts == "" then null
  else (($opts | capture("--max-old-space-size=(?<n>[0-9]+)")) // null | if . == null then null else (.n | tonumber) * 1048576 end)
  end;

# Round bytes up to a multiple of 64Mi.
def round_up_64mi: ((. + 67108863) / 67108864 | floor) * 67108864;

($pods[0] | items) as $allpods
| ($nodes[0] | items | map({key: .metadata.name, value: .}) | from_entries) as $nodemap
| ($node_pods[0] | items) as $npods
| ($node_events[0] | items) as $nevs
| ($metrics[0] != null) as $have_metrics
| ($metrics[0] | items
   | map({key: .metadata.name, value: ((.containers // []) | map({key: .name, value: (.usage.memory | mem_bytes)}) | from_entries)})
   | from_entries) as $usage
| [ $allpods[] as $p
    | $p.metadata.namespace as $ns
    | ($p | owner_workload) as $owner
    | (
        (if $p.status.reason == "Evicted" and (($p.status.message // "") | test("memory")) then
           (($p.status.message | capture("Container (?<c>[^ ]+) was using (?<used>[^,]+), request is (?<req>[^,]+)")) // null) as $m
           | {id: "oom.evicted_memory_pressure", severity: "high", object: ($p | pod_ref),
              title: "Pod was evicted because its node ran low on memory (node-pressure eviction, not a container OOM kill)",
              evidence: (["Message: \($p.status.message)", "Node: \($p.spec.nodeName // "unknown")"]
                + (if $m != null then ["Container \($m.c) was using \($m.used | mem_bytes | human_bytes) against a request of \($m.req | mem_bytes | human_bytes)"] else [] end)),
              next_steps: ["The kubelet evicts the pods whose usage most exceeds their memory request first; set the request close to real usage so the scheduler reserves that memory.",
                           "Check the node's memory pressure and what else runs there with the k8s-node-pressure skill."],
              route_to: "k8s-node-pressure"}
         else empty end),
        (if ($p.status.qosClass // "") == "BestEffort" then
           {id: "oom.besteffort", severity: "medium", object: ($p | pod_ref),
            title: "Pod has no memory requests or limits (BestEffort QoS), so it is evicted first under node memory pressure",
            evidence: ["QoS class: BestEffort"],
            next_steps: ["Set memory requests (and usually limits) from observed usage so the scheduler reserves memory for it."], route_to: null}
         else empty end),
        ($p | container_views) as $c
        | "pod/\($ns)/\($c.pod) \(if $c.init then "init-container" else "container" end)/\($c.name)" as $obj
        | ($c.spec.resources.limits.memory // null | mem_bytes) as $limit
        | ($c.spec.resources.requests.memory // null | mem_bytes) as $request
        | ($usage[$c.pod][$c.name] // null) as $used
        | ($c.status.lastState.terminated // $c.status.state.terminated // null) as $term
        | (($term.reason // "") == "OOMKilled") as $oom
        | ($c.status.restartCount // 0) as $restarts
        | "Memory limit: \($limit | human_bytes), request: \($request | human_bytes), QoS: \($p.status.qosClass // "unknown")" as $resline
        | (if $used != null then "Current working set: \($used | human_bytes)" + (if $limit != null then " (\(pct($used; $limit))% of the limit)" else "" end)
           elif $have_metrics then "Current working set: not reported for this container"
           else "Current working set: unknown (metrics API unavailable)" end) as $useline
        | (if $owner != null and ($owner.kind == "Deployment" or $owner.kind == "StatefulSet" or $owner.kind == "DaemonSet")
           then "\($owner.kind | ascii_downcase)/\($owner.name)" else null end) as $wl
        | (if $oom and $limit != null then
             ($limit * 1.5 | round_up_64mi) as $suggest
             | {id: "oom.container_limit", severity: "high", object: $obj,
                title: "Container is OOM-killed by its own memory limit (\($limit | human_bytes))",
                evidence: [$resline,
                  "Last OOM kill: \($term.finishedAt | age($now) | human_duration) ago"
                    + (if $term.startedAt != null and $term.finishedAt != null then ", after running \((($term.finishedAt | ts_epoch) - ($term.startedAt | ts_epoch)) | human_duration)" else "" end)
                    + "; restarts: \($restarts)",
                  $useline],
                next_steps: ([
                  (if $used != null and (pct($used; $limit) // 0) >= 80
                   then "The working set is already \(pct($used; $limit))% of the limit shortly after a restart: the limit is too low for this workload, or memory grows fast."
                   else "Graph the working set against the limit over the last day to tell steady growth (a leak) from spikes: container_memory_working_set_bytes{namespace=\"\($ns)\",container=\"\($c.name)\"}" end),
                  "Check runtime heap settings against the limit (JVM -Xmx or MaxRAMPercentage, Go GOMEMLIMIT, Node.js --max-old-space-size)."]
                  + (if $wl != null then ["Proposed (HUMAN-RUN): kubectl set resources \($wl) -n \($ns) -c \($c.name) --limits=memory=\($suggest | human_bytes) (1.5x). Blast radius: rolling restart of every replica. Rollback: kubectl rollout undo \($wl) -n \($ns)"] else [] end)),
                route_to: null}
           elif $oom then
             {id: "oom.no_limit_kill", severity: "high", object: $obj,
              title: "Container was OOM-killed without a memory limit: the node itself ran out of memory",
              evidence: [$resline, "Last OOM kill: \($term.finishedAt | age($now) | human_duration) ago; restarts: \($restarts)", $useline],
              next_steps: ["Set a memory request and limit from observed usage so one container cannot exhaust the node.", "Check node memory pressure with the k8s-node-pressure skill."],
              route_to: "k8s-node-pressure"}
           elif ($term.exitCode // 0) == 137 and $restarts > 0 then
             {id: "oom.not_oom_137", severity: "medium", object: $obj,
              title: "Exit code 137 without OOMKilled: the container was SIGKILLed, but not for memory",
              evidence: ["Last termination: reason=\($term.reason // "") exitCode=137; restarts: \($restarts)", $resline, $useline],
              next_steps: ["Exit 137 without the OOMKilled reason usually means a liveness probe kill or an external SIGKILL; run k8s-crashloop-triage."],
              route_to: "k8s-crashloop-triage"}
           elif $limit != null and $used != null and (pct($used; $limit) // 0) >= 90 then
             {id: "oom.near_limit", severity: "medium", object: $obj,
              title: "Working set is \(pct($used; $limit))% of the memory limit; an OOM kill is likely",
              evidence: [$resline, $useline],
              next_steps: ["Watch the trend; if it keeps growing, raise the limit or fix the leak before the container is killed."], route_to: null}
           else empty end),
          (opt_env($c; ["JAVA_TOOL_OPTIONS", "JAVA_OPTS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS"]) as $jopts
           | jvm_heap($jopts) as $h
           | opt_env($c; ["NODE_OPTIONS"]) as $nopts
           | node_heap($nopts) as $nh
           | (if $limit != null and $h != null and $h.xmx != null and $h.xmx >= ($limit * 0.9) then
                {id: "oom.heap_exceeds_limit", severity: (if $h.xmx >= $limit then "high" else "medium" end), object: $obj,
                 title: "JVM maximum heap (-Xmx \($h.xmx | human_bytes)) does not fit in the memory limit (\($limit | human_bytes))",
                 evidence: ["JVM options: \($jopts)", $resline],
                 next_steps: ["Keep the heap well below the limit (about 70-75%) to leave room for metaspace, threads and direct buffers; prefer -XX:MaxRAMPercentage=70 over a fixed -Xmx."], route_to: null}
              elif $limit != null and $h != null and $h.ram_pct != null and $h.ram_pct > 80 then
                {id: "oom.heap_percentage_high", severity: "medium", object: $obj,
                 title: "JVM MaxRAMPercentage=\($h.ram_pct) leaves little room for non-heap memory",
                 evidence: ["JVM options: \($jopts)", $resline],
                 next_steps: ["Lower MaxRAMPercentage to about 70-75 so non-heap memory fits in the limit."], route_to: null}
              else empty end),
             (if $limit != null and $nh != null and $nh >= ($limit * 0.9) then
                {id: "oom.heap_exceeds_limit", severity: (if $nh >= $limit then "high" else "medium" end), object: $obj,
                 title: "Node.js --max-old-space-size (\($nh | human_bytes)) does not fit in the memory limit (\($limit | human_bytes))",
                 evidence: ["NODE_OPTIONS: \($nopts)", $resline],
                 next_steps: ["Set --max-old-space-size to about 75% of the limit."], route_to: null}
              else empty end)),
          (if $request != null and $used != null and $used > ($request * 2) and ($oom | not) then
             {id: "oom.request_below_usage", severity: "low", object: $obj,
              title: "Working set (\($used | human_bytes)) is more than twice the memory request (\($request | human_bytes))",
              evidence: [$resline, $useline],
              next_steps: ["Under node memory pressure the kubelet evicts the pods furthest above their request first; raise the request toward real usage."], route_to: null}
           else empty end)
      )
  ] as $podf
| ([$allpods[].spec.nodeName // empty] | unique) as $nodenames
| [ $nodenames[] as $n
    | ($nodemap[$n] // null) as $node
    | (if $node != null and ([($node.status.conditions // [])[] | select(.type == "MemoryPressure" and .status == "True")] | length) > 0 then
         ($node.status.conditions[] | select(.type == "MemoryPressure")) as $cond
         | {id: "oom.node_memory_pressure", severity: "high", object: "node/\($n)",
            title: "Node \($n) reports MemoryPressure",
            evidence: ["MemoryPressure=True since \($cond.lastTransitionTime // "unknown"): \($cond.message // "")",
                       "Allocatable memory: \($node.status.allocatable.memory | mem_bytes | human_bytes)"],
            next_steps: ["The kubelet is evicting pods on this node; run the k8s-node-pressure skill to see what consumes memory there."],
            route_to: "k8s-node-pressure"}
       else empty end),
      (if $node != null and ($npods | length) > 0 then
         ([$npods[] | select(.spec.nodeName == $n and (.status.phase == "Running" or .status.phase == "Pending"))
           | (.spec.containers // [])[] | ((.resources.limits.memory // null | mem_bytes) // 0)] | add // 0) as $lim
         | ($node.status.allocatable.memory | mem_bytes) as $alloc
         | if $alloc != null and $alloc > 0 and (pct($lim; $alloc) // 0) >= 150 then
             {id: "oom.node_overcommitted", severity: "medium", object: "node/\($n)",
              title: "Memory limits on node \($n) add up to \(pct($lim; $alloc))% of allocatable memory",
              evidence: ["Sum of container memory limits (running and pending pods): \($lim | human_bytes); allocatable: \($alloc | human_bytes)"],
              next_steps: ["If several pods peak together the node runs out of memory and pods are killed or evicted; align requests with real usage or spread the workloads."],
              route_to: null}
           else empty end
       else empty end),
      ([$nevs[] | select(.involvedObject.kind == "Node" and .involvedObject.name == $n and .reason == "SystemOOM")] as $soom
       | if ($soom | length) > 0 then
           {id: "oom.system_oom", severity: "medium", object: "node/\($n)",
            title: "Kernel OOM killer fired on node \($n) (\($soom | map(event_count) | add) time(s))",
            evidence: ["Latest: \($soom | max_by(event_time) | .message) at \($soom | max_by(event_time) | event_time)"],
            next_steps: ["SystemOOM events mean the node as a whole ran out of memory; check node memory pressure and pods without limits."],
            route_to: "k8s-node-pressure"}
         else empty end)
  ] as $nodef
| ($podf + $nodef)
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: null}) as $findings
| {
    title: "OOM forensics",
    findings: $findings,
    notes: (["Analyzed \($allpods | length) pod(s) on \($nodenames | length) node(s)."]
      + (if $have_metrics then [] else ["Metrics API data was not available, so working-set comparisons were skipped."] end)
      + (if ($findings | map(select(.id == "oom.container_limit" or .id == "oom.no_limit_kill" or .id == "oom.evicted_memory_pressure")) | length) == 0
         then ["No OOM kills or memory evictions found in the selected pods."] else [] end))
  }
