# node-pressure.jq - explain NotReady nodes, node pressure, evictions and
# kubelet/kube-proxy version skew. Inputs (from node-pressure.sh via
# ro_report): $nodes, $selection, $node_pods, $node_events, $pod_events,
# $node_metrics, $version, $now. Output: {title, findings, notes}.
include "_k8s";

def in_list($xs): . as $x | ($xs | index($x)) != null;

def ago($t):
  if $t == null then "at an unknown time"
  else ($t | age($now)) as $a
    | if $a == null then "at an unknown time"
      elif $a < 0 then "in the future (check for clock skew)"
      else "\($a | human_duration) ago"
      end
  end;

def secs_since($t): if $t == null then null else ($t | age($now)) end;

def pct_str($a; $b): pct($a; $b) as $p | if $p == null then "n/a" else "\($p)%" end;

def taint_str: "\(.key)\(if (.value // "") != "" then "=\(.value)" else "" end):\(.effect)";

def cond_line:
  "\(.type)=\(.status) since \(.lastTransitionTime // "unknown") (\(ago(.lastTransitionTime)))"
  + (if (.reason // "") != "" then "; reason \(.reason)" else "" end)
  + (if (.message // "") != "" then ": \(.message | .[0:300])" else "" end);

# "v1.37.2-eks-1" -> {major: 1, minor: 37}; null when unparseable.
def minor_of:
  if type != "string" then null
  else (capture("^v?(?<maj>[0-9]+)\\.(?<min>[0-9]+)") // null)
    | if . == null then null else {major: (.maj | tonumber), minor: (.min | tonumber)} end
  end;
def vnum: .major * 1000 + .minor;

# Version from an image reference: "registry.k8s.io/kube-proxy:v1.37.0" -> "v1.37.0".
def image_version:
  (capture(":v?(?<v>[0-9]+\\.[0-9]+[^@]*)") // null) | if . == null then null else "v" + .v end;

def names_line($names):
  "Nodes: " + ($names[0:10] | join(", ")) + (if ($names | length) > 10 then " and \(($names | length) - 10) more" else "" end);
def nodes_obj($names):
  if ($names | length) == 1 then "node/\($names[0])" else "node/\($names[0]) and \(($names | length) - 1) more" end;

# One line per event reason: "EvictionThresholdMet x3, last 8m ago: Attempting to reclaim memory".
def ev_lines($evs):
  [$evs | group_by(.reason)[]
   | (map(event_count) | add) as $n
   | (max_by(event_time | ts_epoch // 0)) as $l
   | "Event \($l.reason) x\($n), last \(ago($l | event_time)): \(($l.message // "") | .[0:300])"];

def latest_time($evs): ($evs | map(event_time) | map(select(. != null)) | sort_by(ts_epoch) | last);

# Events older than a day are history: lower the severity.
def ev_sev($evs; $sev):
  (secs_since(latest_time($evs)) // 0) as $a | if $a > 86400 then "low" else $sev end;

# Which node condition an event reports pressure for, or null.
def pressure_event_condition:
  if .reason == "EvictionThresholdMet" then
    ((.message // "")
     | if test("memory") then "MemoryPressure"
       elif test("ephemeral-storage|inodes") then "DiskPressure"
       elif test("pids") then "PIDPressure"
       else null
       end)
  elif .reason == "NodeHasInsufficientMemory" then "MemoryPressure"
  elif .reason == "NodeHasDiskPressure" then "DiskPressure"
  elif .reason == "NodeHasInsufficientPID" then "PIDPressure"
  else null
  end;

def handled_node_events:
  ["NodeNotReady", "NodeReady", "EvictionThresholdMet", "NodeHasInsufficientMemory", "NodeHasDiskPressure",
   "NodeHasInsufficientPID", "ImageGCFailed", "FreeDiskSpaceFailed", "Rebooted", "SystemOOM"];

def standard_conditions: ["Ready", "MemoryPressure", "DiskPressure", "PIDPressure", "NetworkUnavailable"];

def condition_taint:
  {"MemoryPressure": "node.kubernetes.io/memory-pressure", "DiskPressure": "node.kubernetes.io/disk-pressure",
   "PIDPressure": "node.kubernetes.io/pid-pressure", "NetworkUnavailable": "node.kubernetes.io/network-unavailable"};

# Limits of one pod: sums over app containers and native sidecars.
def pod_limits:
  ([(.spec.containers // [])[]] + [(.spec.initContainers // [])[] | select(.restartPolicy == "Always")]) as $cs
  | {cpu: ($cs | map(((.resources.limits.cpu // null) | cpu_milli) // 0) | add // 0),
     mem: ($cs | map(((.resources.limits.memory // null) | mem_bytes) // 0) | add // 0),
     mem_unbounded: ($cs | map(select((.resources.limits.memory // null) == null)) | length)};

# ------------------------------------------------------------ evictions ----

# Message (input) and optional starved_resource annotation -> category.
def eviction_category($starved):
  (if $starved == "memory" then "memory"
   elif $starved == "ephemeral-storage" or $starved == "inodes" then "ephemeral_storage"
   elif $starved == "pids" then "pids"
   else null
   end) as $s
  | if $s != null then $s
    elif test("low on resource: memory") or test("had condition: .*MemoryPressure") then "memory"
    elif test("low on resource: (ephemeral-storage|inodes)") or test("had condition: .*DiskPressure") then "ephemeral_storage"
    elif test("low on resource: pids") or test("had condition: .*PIDPressure") then "pids"
    elif test("ephemeral local storage|EmptyDir volume") then "storage_limit"
    else "other"
    end;

def pod_eviction_time:
  ([(.status.conditions // [])[] | select(.type == "DisruptionTarget") | .lastTransitionTime // empty] | first)
  // ([(.status.containerStatuses // [])[] | .state.terminated.finishedAt // empty] | max)
  // .status.startTime // .metadata.creationTimestamp // null;

# Evicted pods (Failed pod objects) and Evicted events, merged per pod.
def eviction_records($pods; $pevs):
  ([$pods[] | select(.status.reason == "Evicted")
    | {key: "\(.metadata.namespace)/\(.metadata.name)", ns: .metadata.namespace, name: .metadata.name,
       node: .spec.nodeName, msg: (.status.message // ""), t: pod_eviction_time, starved: null,
       owner: owner_workload, src: "pod"}]
   + [$pevs[]
      | {key: "\(.involvedObject.namespace)/\(.involvedObject.name)", ns: .involvedObject.namespace,
         name: .involvedObject.name, node: (.source.host // .reportingInstance // null), msg: (.message // ""),
         t: event_time, starved: (.metadata.annotations.starved_resource // null), owner: null, src: "event"}])
  | group_by(.key)
  | map((map(select(.src == "pod")) | first) as $p
        | (map(select(.src == "event")) | first) as $e
        | ($p // $e)
          + {node: ($p.node // $e.node // null), starved: ($e.starved // null),
             msg: (if ($p.msg // "") != "" then $p.msg else ($e.msg // "") end),
             t: ([.[].t | select(. != null)] | sort_by(ts_epoch) | last),
             deleted: ($p == null)})
  | map(.starved as $s | . + {cat: (.msg | eviction_category($s))});

def quantity_text: (mem_bytes // 0) as $b | if $b == 0 then "no request" else "request \($b | human_bytes)" end;

def eviction_detail:
  (.msg | capture("Container (?<c>[^ ]+) was using (?<u>[^,]+), request is (?<r>[^,]+)") // null) as $m
  | (.msg | capture("low on resource: (?<r>[a-z-]+)") // null) as $low
  | if $m != null then "container \($m.c) used \($m.u | mem_bytes | human_bytes), \($m.r | quantity_text)"
    elif (.msg | test("had condition")) then "rejected at admission because the \(.msg | sub("^The node had condition: "; "node had condition ") | sub("[. ]+$"; ""))"
    elif $low != null then "evicted while the node was low on \($low.r)"
    else (.msg | sub("[. ]+$"; "") | .[0:200])
    end;

def eviction_meta:
  {memory: {what: "it ran low on memory", route: "k8s-oom-forensics",
            next: ["Under memory pressure the kubelet evicts BestEffort pods first, then the pods whose usage most exceeds their memory request; set requests close to real usage so the scheduler reserves that memory.",
                   "Analyze the evicted workloads (requests vs working set, limits, heap settings) with the k8s-oom-forensics skill in their namespace."]},
   ephemeral_storage: {what: "it ran low on disk (ephemeral storage)", route: null,
            next: ["Ephemeral-storage usage counts container logs, writable layers and emptyDir volumes; pods using the most above their ephemeral-storage request are evicted first.",
                   "Set ephemeral-storage requests and limits, and sizeLimit on emptyDir volumes, for the pods that write the most to local disk."]},
   pids: {what: "it ran low on process IDs", route: null,
            next: ["Find the workload that forks processes or spawns threads without bound; a kubelet podPidsLimit keeps one pod from exhausting the node."]},
   storage_limit: {what: "they exceeded their own ephemeral-storage limit or emptyDir sizeLimit (not node pressure)", route: null,
            next: ["These evictions are caused by each pod's own limit, not by the node: raise the limit or make the container write less to local disk (files in the writable layer and emptyDir count; logs are rotated)."]},
   other: {what: "of a reason the script does not classify", route: null,
            next: ["Read the eviction messages in the evidence."]}};

def eviction_finding($n; $cat; $recs; $pods_read):
  ($recs | sort_by(.t | ts_epoch // 0) | reverse) as $sorted
  | ($sorted[0].t) as $latest
  | secs_since($latest) as $age
  | ($recs | length) as $cnt
  | eviction_meta[$cat] as $m
  | (if $cat == "storage_limit" or $cat == "other" then (if $age != null and $age > 3600 then "low" else "medium" end)
     elif $age == null then "medium"
     elif $age <= 3600 then "high"
     elif $age <= 86400 then "medium"
     else "low"
     end) as $sev
  | (($sorted | map(.msg) | map(select(test("Threshold quantity"))) | first // null)
     | if . == null then null else (capture("Threshold quantity: (?<q>[^,]+), available: (?<a>[0-9A-Za-z]+)") // null) end) as $th
  | finding("node.evicted_\($cat)"; $sev; "node/\($n)";
      "\($cnt) pod(s) were evicted from node \($n) because \($m.what)";
      (["Evictions: \($cnt), latest \(ago($latest))"]
       + (if $th != null then
            (if $cat == "pids" then ["Eviction threshold: \($th.q) PIDs must stay free; \($th.a) were free"]
             else ["Eviction threshold: \($th.q | mem_bytes | human_bytes) must stay available; \($th.a | mem_bytes | human_bytes) was available"]
             end)
          else [] end)
       + [$sorted[0:5][]
          | "\(.ns)/\(.name)"
            + (if .owner != null then " (\(.owner.kind) \(.owner.name))" else "" end)
            + ": \(eviction_detail), \(ago(.t))"
            + (if .deleted then (if $pods_read then " (pod object already deleted; from its event)" else " (from its event)" end) else "" end)]
       + (if $cnt > 5 then ["... and \($cnt - 5) more"] else [] end));
      $m.next + ["List evicted pods: kubectl get events -A --field-selector reason=Evicted --sort-by=.lastTimestamp"];
      $m.route);

# -------------------------------------------------------------- per node ----

def node_resources($c):
  ($c.node.status.allocatable // {}) as $a
  | {alloc_cpu: (($a.cpu // null) | cpu_milli), alloc_mem: (($a.memory // null) | mem_bytes),
     alloc_pods: ((($a.pods // null) | tonumber?) // null),
     req_cpu: ($c.active | map(pod_requests.cpu) | add // 0), req_mem: ($c.active | map(pod_requests.mem) | add // 0),
     lim_cpu: ($c.active | map(pod_limits.cpu) | add // 0), lim_mem: ($c.active | map(pod_limits.mem) | add // 0),
     no_mem_limit: [$c.active[] | select(pod_limits.mem_unbounded > 0) | "\(.metadata.namespace)/\(.metadata.name)"],
     pods: ($c.active | length), use_cpu: $c.usage.cpu, use_mem: $c.usage.mem};

# "requests 950m (24%), limits 1.5 (38%), usage 410m (10%) of 3.9 allocatable";
# requests and limits only when the node's pods were read, usage only with metrics.
def res_text($pods_read; $req; $lim; $use; $alloc; fmt):
  ([(if $pods_read then "requests \($req | fmt) (\(pct_str($req; $alloc)))", "limits \($lim | fmt) (\(pct_str($lim; $alloc)))" else empty end),
    (if $use != null then "usage \($use | fmt) (\(pct_str($use; $alloc)))" else empty end)]
   | join(", ")) as $p
  | (if $p == "" then "" else $p + " of " end) + "\($alloc | fmt) allocatable";

def no_limit_text($r):
  ($r.no_mem_limit[0:5] | join(", ")) + (if ($r.no_mem_limit | length) > 5 then " and \(($r.no_mem_limit | length) - 5) more" else "" end);

def cpu_text($c; $r): res_text($c.pods_read; $r.req_cpu; $r.lim_cpu; $r.use_cpu; $r.alloc_cpu; human_cpu);
def mem_text($c; $r): res_text($c.pods_read; $r.req_mem; $r.lim_mem; $r.use_mem; $r.alloc_mem; human_bytes);

def taint_lines($c; $key):
  [$c.taints[] | select(.key == $key)
   | "Taint \(taint_str)" + (if .timeAdded then " added \(ago(.timeAdded))" else "" end)
     + (if .effect == "NoExecute" then ": pods without a matching toleration are evicted, and pods with the default 300s toleration are evicted 5m after the taint was added"
          + (if (secs_since(.timeAdded) // 0) > 300 then " (that time has passed)" else "" end)
        else ": new pods without a matching toleration are not scheduled here" end)];

def pods_lines($c):
  if $c.pods_read then
    ([$c.pods[] | select(.metadata.deletionTimestamp != null)] | length) as $term
    | ["Pods on the node: \($c.active | length) active" + (if $term > 0 then ", \($term) terminating" else "" end)]
  else [] end;

def not_ready_cause($r):
  ($r.message // "") as $msg
  | if ($msg | test("network|\\bcni\\b"; "i")) then "the container network (CNI) is not ready"
    elif ($msg | test("PLEG")) then "PLEG is not healthy (the container runtime is not responding)"
    elif ($msg | test("container runtime|runtime is down"; "i")) then "the container runtime is down"
    elif ($msg | test("shutting down"; "i")) then "the node is shutting down"
    else "the kubelet reports \($r.reason // "a problem")"
    end;

def not_ready_hint($msg; $n):
  if ($msg | test("network|\\bcni\\b"; "i")) then
    "The container network (CNI) is not ready on this node. Check the CNI DaemonSet pod on it: kubectl get pods -n kube-system -o wide --field-selector spec.nodeName=\($n), then kubectl logs -n kube-system <cni-pod> --tail=100."
  elif ($msg | test("PLEG")) then
    "PLEG is not healthy: the container runtime does not answer the kubelet in time (overload, hung containers or slow disk). Ask someone with node access to check the runtime: crictl info; journalctl -u containerd --since -30min."
  elif ($msg | test("container runtime|runtime is down"; "i")) then
    "The container runtime is down or not ready. Ask someone with node access to check it: systemctl status containerd; journalctl -u containerd --since -30min."
  elif ($msg | test("shutting down"; "i")) then
    "The node is shutting down (graceful node shutdown); this is expected during maintenance or when a spot or preemptible machine is reclaimed."
  elif ($msg | test("missing node capacity"; "i")) then
    "The kubelet cannot read the node's capacity (cAdvisor or cgroup problems); check the kubelet logs on the node."
  else
    "Read the full condition message and recent node events: kubectl describe node \($n)"
  end;

def ready_findings($c):
  $c.ready as $r
  | ($r.lastHeartbeatTime // null) as $hb
  | [$c.events[] | select(.reason == "NodeNotReady")] as $nre
  | if $c.rs == "True" then
      (if $hb != null and (secs_since($hb) // 0) > 600 then
         finding("node.heartbeat_stale"; "low"; $c.obj;
           "Node \($c.name) is Ready, but its status was last updated \(ago($hb))";
           ["Ready condition lastHeartbeatTime: \($hb)",
            "The kubelet posts node status at least every 5m (nodeStatusReportFrequency default) and renews its Lease in kube-node-lease every 10s; the Lease alone keeps the node Ready"];
           ["Check whether the kubelet still renews its Lease: kubectl get lease \($c.name) -n kube-node-lease -o jsonpath='{.spec.renewTime}' (needs read access to leases).",
            "A stale status with a fresh Lease means the kubelet's status loop is stuck; ask someone with node access to read journalctl -u kubelet --since -30min.",
            "If the capture is old, or the clock of the machine running the script is wrong, this finding is a false alarm."];
           null)
       else empty end),
      (if ($nre | length) > 0 then
         finding("node.ready_flapping"; ev_sev($nre; "medium"); $c.obj;
           "Node \($c.name) went NotReady \($nre | map(event_count) | add) time(s) recently and recovered";
           ["Ready=True since \($r.lastTransitionTime // "unknown") (\(ago($r.lastTransitionTime)))"]
             + ev_lines([$c.events[] | select(.reason == "NodeNotReady" or .reason == "NodeReady")]);
           ["Repeated NotReady periods usually come from kubelet or runtime restarts, CPU or memory starvation on the node, or a flaky network path to the API server.",
            "Correlate with Rebooted, SystemOOM and EvictionThresholdMet events and with node CPU and memory usage; ask someone with node access for journalctl -u kubelet around those times."];
           null)
       else empty end)
    elif $c.rs == "False" then
      ($r.message // "") as $msg
      | [$c.pods[] | select(.metadata.namespace == "kube-system" and is_active_pod
                            and ((((.status.conditions // []) | map(select(.type == "Ready")) | first) // {}).status // "False") != "True")
         | .metadata.name
           + (([(.status.containerStatuses // [])[] | .state.waiting.reason // empty] | first) as $w
              | if $w != null then " (\($w))" else "" end)] as $sysbad
      | finding("node.not_ready"; "critical"; $c.obj;
          "Node \($c.name) is NotReady: \(not_ready_cause($r))";
          ([$r | cond_line]
           + (if $hb != null then
                ["Last heartbeat \(ago($hb))"
                 + (if (secs_since($hb) // 0) <= 120 then ": the kubelet is running and posting status, and reports itself not ready"
                    else ": the status is stale as well, so the kubelet may have stopped" end)]
              else [] end)
           + taint_lines($c; "node.kubernetes.io/not-ready")
           + pods_lines($c)
           + (if ($sysbad | length) > 0 then ["kube-system pods on this node that are not ready: \($sysbad | join(", "))"] else [] end)
           + ev_lines($nre));
          [not_ready_hint($msg; $c.name),
           "See the conditions, taints and recent events: kubectl describe node \($c.name)",
           "Deployments recreate evicted pods on other nodes; StatefulSet pods are recreated only after their old pod is gone. Before anyone drains or replaces the node, check what that would break with the k8s-pdb-drain-readiness skill."];
          null)
    else
      finding("node.unreachable"; "critical"; $c.obj;
        (if $hb != null then "Node \($c.name) is unreachable: its kubelet has not reported status for \(secs_since($hb) | human_duration) (Ready=\($c.rs))"
         else "Node \($c.name) is unreachable: its kubelet has never reported status (Ready=\($c.rs))" end);
        ((if $r != null then [$r | cond_line] else ["The node has no Ready condition: the kubelet never posted status"] end)
         + (if $hb != null then
              ["Last heartbeat \(ago($hb)) (\($hb)); the node controller marks a node Unknown after node-monitor-grace-period (default 50s) without a status update or Lease renewal"]
            else [] end)
         + taint_lines($c; "node.kubernetes.io/unreachable")
         + pods_lines($c)
         + ev_lines($nre));
        ["The control plane has not heard from this node's kubelet: the machine may be down, the kubelet or container runtime may have crashed, or the network between the node and the API server is broken.",
         "Check the machine in the cloud console or hypervisor, then ask someone with node access: systemctl status kubelet containerd; journalctl -u kubelet --since -30min.",
         "Pods on an unreachable node stay Terminating until the kubelet confirms; StatefulSet pods are not recreated elsewhere until the node is known to be gone (see references/conditions-and-taints.md, out-of-service).",
         "Before anyone drains or deletes the node, check what that would break with the k8s-pdb-drain-readiness skill."];
        null)
    end;

def pressure_findings($c; $r):
  ($c.node.status.conditions // [])[] as $cond
  | select($cond.status == "True")
  | $cond.type as $t
  | [$c.events[] | select(pressure_event_condition == $t)] as $pe
  | (taint_lines($c; condition_taint[$t] // "")) as $tl
  | if $t == "MemoryPressure" then
      [$c.evictions[] | select(.cat == "memory")] as $ev
      | finding("node.memory_pressure"; "high"; $c.obj;
          "Node \($c.name) reports MemoryPressure: the kubelet is evicting pods to reclaim memory";
          ([$cond | cond_line, "Memory: \(mem_text($c; $r))"] + $tl + ev_lines($pe)
           + (if ($ev | length) > 0 then ["Pods evicted for memory: \($ev | length) (see node.evicted_memory)"] else [] end)
           + (if $c.pods_read and ($r.no_mem_limit | length) > 0 then ["Pods with a container that has no memory limit: \(no_limit_text($r))"] else [] end));
          ["The kubelet evicts BestEffort pods first, then the pods whose memory usage most exceeds their request, until memory.available is back above its threshold (default 100Mi).",
           "Find the largest consumers: kubectl get pods -A -o wide --field-selector spec.nodeName=\($c.name), then kubectl top pods -n <namespace> --sort-by=memory.",
           "If node usage is far above the sum of its pods' usage, memory is used outside pods (system daemons, kernel); compare kubectl top node with kubectl top pods.",
           "Analyze the affected workloads' requests, limits and heap settings with the k8s-oom-forensics skill."];
          "k8s-oom-forensics")
    elif $t == "DiskPressure" then
      [$c.evictions[] | select(.cat == "ephemeral_storage")] as $ev
      | ([$c.events[] | select(.reason == "ImageGCFailed" or .reason == "FreeDiskSpaceFailed")] | length > 0) as $gcfail
      | finding("node.disk_pressure"; "high"; $c.obj;
          "Node \($c.name) reports DiskPressure: the kubelet is reclaiming disk and evicting pods";
          ([$cond | cond_line,
            "Ephemeral storage allocatable: \((($c.node.status.allocatable["ephemeral-storage"] // null) | mem_bytes) | human_bytes) (capacity \((($c.node.status.capacity["ephemeral-storage"] // null) | mem_bytes) | human_bytes))"]
           + $tl + ev_lines($pe)
           + (if ($ev | length) > 0 then ["Pods evicted for ephemeral storage: \($ev | length) (see node.evicted_ephemeral_storage)"] else [] end));
          (["The kubelet first deletes unused images and dead containers, then evicts pods by ephemeral-storage usage (container logs, writable layers, emptyDir) until nodefs/imagefs are back above their thresholds (defaults nodefs.available<10%, imagefs.available<15%)."]
           + (if $gcfail then ["Image garbage collection could not free enough space (see node.image_gc_failed), so unused images are not what fills the disk."] else [] end)
           + ["Ask someone with node access to see what fills the disk (read-only): df -h /var/lib/kubelet /var/lib/containerd /var/log; du -sh /var/log/pods/* | sort -h | tail; crictl images.",
              "Set ephemeral-storage requests and limits, and sizeLimit on emptyDir volumes, for the pods that write the most to local disk."]);
          null)
    elif $t == "PIDPressure" then
      [$c.evictions[] | select(.cat == "pids")] as $ev
      | finding("node.pid_pressure"; "high"; $c.obj;
          "Node \($c.name) reports PIDPressure: it is running out of process IDs";
          ([$cond | cond_line] + $tl + ev_lines($pe)
           + (if ($ev | length) > 0 then ["Pods evicted for PIDs: \($ev | length) (see node.evicted_pids)"] else [] end));
          ["Processes and threads on the node are close to the PID limit; new processes (including the kubelet's own) fail, and the kubelet evicts the pods using the most PIDs.",
           "Find the workload that forks or spawns threads without bound (a shell loop, a thread leak); ask someone with node access: ps -e -o pid,nlwp,comm --sort=-nlwp | head.",
           "Proposed (HUMAN-RUN): set podPidsLimit in the kubelet configuration so one pod cannot exhaust the node. Blast radius: processes in pods above the limit fail to start, and the kubelet must be restarted on each node. Rollback: remove podPidsLimit and restart the kubelet."];
          null)
    elif $t == "NetworkUnavailable" then
      finding("node.network_unavailable"; "high"; $c.obj;
        "Node \($c.name) reports NetworkUnavailable: pod networking on it is not configured";
        [$cond | cond_line] + $tl;
        ["NetworkUnavailable is set by the cloud route controller or the CNI plugin, not by the kubelet; pods on this node cannot reach pods elsewhere until it clears.",
         "Check the CNI pods on the node: kubectl get pods -n kube-system -o wide --field-selector spec.nodeName=\($c.name); for cloud routes, read the cloud-controller-manager logs."];
        null)
    elif ($t | in_list(standard_conditions)) then empty
    else
      finding("node.problem_condition"; "medium"; $c.obj;
        "Node \($c.name) reports \($t)=True";
        [$cond | cond_line];
        ["Non-standard conditions come from node-problem-detector or a provider agent and point at a kernel, filesystem or runtime problem on the host; read the message and the host's system logs."];
        null)
    end;

def recent_pressure_findings($c):
  if $c.rs == "Unknown" then empty
  else
    ["MemoryPressure", "DiskPressure", "PIDPressure"][] as $t
    | ($c.node | node_condition($t)) as $cond
    | select(($cond.status // "False") != "True")
    | [$c.events[] | select(pressure_event_condition == $t)] as $pe
    | select(($pe | length) > 0)
    | finding("node.recent_pressure"; ev_sev($pe; "medium"); $c.obj;
        "Node \($c.name) had \($t) recently and has recovered";
        (if $cond != null then [$cond | cond_line] else [] end) + ev_lines($pe);
        ["Pressure that comes and goes usually means the node runs close to its eviction thresholds; compare usage with allocatable and look for bursty workloads.",
         "Pods evicted during the episode are listed in node.evicted_* findings when their pods or events are still present."];
        null)
  end;

def taint_findings($c):
  $c.taints[] as $tn
  | $tn.key as $k
  | if $k == "node.kubernetes.io/out-of-service" then
      if $c.rs == "True" then
        finding("node.out_of_service"; "high"; $c.obj;
          "Node \($c.name) is Ready but still tainted out-of-service, so pods are deleted from it and cannot run there";
          ["Taint \($tn | taint_str)" + (if $tn.timeAdded then " added \(ago($tn.timeAdded))" else "" end), "Ready=True since \($c.ready.lastTransitionTime // "unknown") (\(ago($c.ready.lastTransitionTime)))"];
          ["The out-of-service taint is added by hand during non-graceful node shutdown recovery; remove it once the node is repaired.",
           "Proposed (HUMAN-RUN): kubectl taint nodes \($c.name) \($k):\($tn.effect)-. Blast radius: pods can be scheduled on \($c.name) again. Rollback: kubectl taint nodes \($c.name) \($tn | taint_str)"];
          null)
      else
        finding("node.out_of_service"; "info"; $c.obj;
          "Node \($c.name) is marked out-of-service while it is down (expected during non-graceful shutdown recovery)";
          ["Taint \($tn | taint_str)" + (if $tn.timeAdded then " added \(ago($tn.timeAdded))" else "" end)];
          ["Remove the taint after the node is repaired and Ready again."];
          null)
      end
    else
      (if $k == "node.kubernetes.io/not-ready" or $k == "node.kubernetes.io/unreachable" then
         (if $c.rs == "True" then "Ready=True" else null end)
       elif $k == "node.kubernetes.io/unschedulable" then
         (if $c.node.spec.unschedulable != true then "spec.unschedulable is not set" else null end)
       elif ($k | in_list([condition_taint[]])) then
         ([condition_taint | to_entries[] | select(.value == $k) | .key] | first) as $t
         | ($c.node | node_condition($t)) as $cond
         | (if ($cond.status // "False") == "False" then "\($t)=\($cond.status // "absent")" else null end)
       else null
       end) as $mismatch
      | if $mismatch == null then empty
        else
          finding("node.stale_condition_taint"; "low"; $c.obj;
            "Node \($c.name) has taint \($tn | taint_str), but \($mismatch)";
            ["Taint \($tn | taint_str)" + (if $tn.timeAdded then " added \(ago($tn.timeAdded))" else "" end), "Condition: \($mismatch)"];
            ["The node lifecycle controller (kube-controller-manager) adds and removes node.kubernetes.io/* taints from the node's conditions; a mismatch that lasts more than a minute means it is not reconciling, or someone added the taint by hand.",
             "Check kube-controller-manager health and logs before removing the taint.",
             "Proposed (HUMAN-RUN): kubectl taint nodes \($c.name) \($k):\($tn.effect)-. Blast radius: pods without a matching toleration can be scheduled on (or stay on) \($c.name) again. Rollback: kubectl taint nodes \($c.name) \($tn | taint_str)"];
            null)
        end
    end;

def cordon_findings($c):
  if $c.node.spec.unschedulable == true then
    finding("node.cordoned"; (if $c.unhealthy then "info" else "medium" end); $c.obj;
      (if $c.unhealthy then "Node \($c.name) is cordoned while it has problems (expected mitigation; uncordon after it recovers)"
       else "Node \($c.name) is cordoned: no new pods are scheduled on it" end);
      (["spec.unschedulable=true"]
       + [$c.taints[] | select(.key == "node.kubernetes.io/unschedulable") | "Taint \(taint_str)"]
       + (if $c.pods_read then ["Pods still running on it: \($c.active | length) (cordoning does not evict pods)"] else [] end));
      ["Confirm the cordon is intentional (maintenance, a drain in progress, or a node being replaced); a forgotten cordon silently removes capacity.",
       "Proposed (HUMAN-RUN): kubectl uncordon \($c.name) once the node is healthy and the work is finished. Blast radius: the scheduler places new pods on \($c.name) again. Rollback: kubectl cordon \($c.name)"];
      null)
  else empty end;

def resource_findings($c; $r):
  (if $c.pods_read and $r.alloc_mem != null and $r.alloc_mem > 0 and (pct($r.lim_mem; $r.alloc_mem) // 0) >= 150 then
     finding("node.memory_overcommit"; "medium"; $c.obj;
       "Memory limits on node \($c.name) add up to \(pct($r.lim_mem; $r.alloc_mem))% of allocatable memory";
       ["Memory: \(mem_text($c; $r))"]
         + (if ($r.no_mem_limit | length) > 0 then ["Pods with a container that has no memory limit (not counted above): \(no_limit_text($r))"] else [] end);
       ["Limits above allocatable are allowed, but when several pods use their limits at once the node runs out of memory: pods are evicted or the kernel OOM killer fires.",
        "The scheduler packs nodes by requests: set requests close to real usage, and spread memory-heavy workloads across nodes."];
       null)
   else empty end),
  (if $r.use_mem != null and (pct($r.use_mem; $r.alloc_mem) // 0) >= 90
      and (($c.node | node_condition("MemoryPressure")).status // "False") != "True" then
     finding("node.memory_usage_high"; "medium"; $c.obj;
       "Memory usage on node \($c.name) is \(pct($r.use_mem; $r.alloc_mem))% of allocatable";
       ["Memory: \(mem_text($c; $r))"];
       ["Usage near allocatable leaves little room before the kubelet's eviction threshold (memory.available, default 100Mi of capacity); the next burst causes MemoryPressure and evictions.",
        "Find the largest consumers: kubectl top pods -A --sort-by=memory; compare their usage with their requests."];
       null)
   else empty end),
  (if $r.use_cpu != null and (pct($r.use_cpu; $r.alloc_cpu) // 0) >= 90 then
     finding("node.cpu_usage_high"; "medium"; $c.obj;
       "CPU usage on node \($c.name) is \(pct($r.use_cpu; $r.alloc_cpu))% of allocatable";
       ["CPU: \(cpu_text($c; $r))"];
       ["CPU is compressible, so there are no CPU evictions, but a saturated node slows the kubelet and the runtime: probes time out and status updates can be late enough to flip the node NotReady.",
        "Find the busiest pods: kubectl top pods -A --sort-by=cpu; CPU limits throttle a container, requests only reserve capacity."];
       null)
   else empty end);

def event_findings($c):
  [$c.events[] | select(.reason == "ImageGCFailed" or .reason == "FreeDiskSpaceFailed")] as $gc
  | [$c.events[] | select(.reason == "Rebooted")] as $rb
  | [$c.events[] | select(.reason == "SystemOOM")] as $oom
  | [$c.events[] | select(.type == "Warning" and ((.reason // "") | in_list(handled_node_events) | not))] as $other
  | (if ($gc | length) > 0 then
       ($gc | map(.message // "") | map(select(test("freed 0 bytes|found 0 bytes eligible"))) | length > 0) as $freed_none
       | finding("node.image_gc_failed"; ev_sev($gc; "medium"); $c.obj;
         "Image garbage collection on node \($c.name) cannot free enough disk space";
         ev_lines($gc);
         ((if $freed_none then ["Image garbage collection freed nothing: every image on the node is in use, so removing images by hand will not help either; the disk is filled by running images, container logs, emptyDir volumes or other files."]
           else ["The kubelet deletes only images that no container uses; the rest of the disk holds running images, container logs, emptyDir volumes or other files."] end)
          + ["Ask someone with node access (read-only): df -h /var/lib/containerd /var/lib/kubelet /var/log; du -sh /var/log/pods/* | sort -h | tail; crictl images.",
             "If the image filesystem is too small for the images the node must run, the fix is a larger disk or fewer, smaller images per node."]);
         null)
     else empty end),
    (if ($rb | length) > 0 then
       finding("node.rebooted"; ev_sev($rb; "medium"); $c.obj;
         "Node \($c.name) rebooted \($rb | map(event_count) | add) time(s) recently";
         ev_lines($rb);
         ["Every pod on the node restarted. Find out why: planned maintenance, a kernel panic, a hardware or cloud host event; check the machine's console and system logs.",
          "Unplanned reboots often follow memory exhaustion; look for SystemOOM events and MemoryPressure before the reboot."];
         null)
     else empty end),
    (if ($oom | length) > 0 then
       finding("node.system_oom"; ev_sev($oom; "medium"); $c.obj;
         "Kernel OOM killer fired on node \($c.name) \($oom | map(event_count) | add) time(s)";
         ev_lines($oom);
         ["A SystemOOM means the node as a whole ran out of memory (not one container hitting its own limit): look for pods without memory limits and for limits that add up to more than allocatable.",
          "Per-container OOMKilled restarts are analyzed with the k8s-oom-forensics skill."];
         null)
     else empty end),
    (if ($other | length) > 0 then
       finding("node.other_warning_events"; "info"; $c.obj;
         "Other Warning events on node \($c.name): \($other | map(.reason) | unique | join(", "))";
         ev_lines($other);
         ["These are not classified by the script; read them in context: kubectl describe node \($c.name)"];
         null)
     else empty end);

def evicted_findings($c):
  $c.evictions | group_by(.cat)[] | eviction_finding($c.name; .[0].cat; .; $c.pods_read);

# ----------------------------------------------------------------- main ----

($selection[0] // {}) as $sel
| ($nodes[0] | items | map({key: .metadata.name, value: .}) | from_entries) as $nodemap
| [($sel.analyze // [])[] | $nodemap[.] // empty] as $analyzed
| ($sel.pod_nodes // []) as $pod_nodes
| ($node_pods[0] != null) as $have_pods
| ($node_pods[0] | items | map(select((.spec.nodeName // "") | in_list($pod_nodes)))) as $npods
| ($node_events[0] | items | map(select(.involvedObject.kind == "Node"))) as $nevs
| ($pod_events[0] | items | map(select(.reason == "Evicted" and (.involvedObject.kind // "Pod") == "Pod"))) as $pevs
| ($node_metrics[0] != null) as $have_metrics
| ($node_metrics[0] | items
   | map({key: .metadata.name, value: {cpu: ((.usage.cpu // null) | cpu_milli), mem: ((.usage.memory // null) | mem_bytes)}})
   | from_entries) as $usage
| ($version[0].serverVersion // null) as $sv
| ($sv.gitVersion // null) as $server_git
| ($server_git | minor_of) as $server
| eviction_records($npods; $pevs) as $evictions
| [ $analyzed[] as $node
    | $node.metadata.name as $n
    | ($node | node_condition("Ready")) as $ready
    | ([$npods[] | select(.spec.nodeName == $n)]) as $pods
    | {name: $n, obj: "node/\($n)", node: $node, ready: $ready, rs: ($ready.status // "Unknown"),
       taints: ($node.spec.taints // []), pods_read: ($have_pods and ($n | in_list($pod_nodes))),
       pods: $pods, active: [$pods[] | select(is_active_pod)],
       events: [$nevs[] | select(.involvedObject.name == $n)],
       usage: ($usage[$n] // null),
       evictions: [$evictions[] | select(.node == $n)],
       unhealthy: (($ready.status // "Unknown") != "True"
                   or any(($node.status.conditions // [])[]; .type != "Ready" and .status == "True"))} as $c
    | node_resources($c) as $r
    | {c: $c, r: $r,
       findings: [ready_findings($c), pressure_findings($c; $r), recent_pressure_findings($c), taint_findings($c),
                  cordon_findings($c), resource_findings($c; $r), evicted_findings($c), event_findings($c)]} ] as $per
| ($per | map(.findings[])) as $nodef
# Kubelet version skew, grouped by kubelet version.
| [$analyzed[] | {name: .metadata.name, kv: (.status.nodeInfo.kubeletVersion // "")}] as $kvs
| [$kvs | group_by(.kv)[]
   | .[0].kv as $v | ($v | minor_of) as $k | map(.name) as $names
   | select($server != null and $k != null)
   | {v: $v, names: $names, d: (($server | vnum) - ($k | vnum)), max: (if $k.major == 1 and $k.minor < 25 then 2 else 3 end)}] as $kgroups
| [$kgroups[]
   | if .d < 0 then
       finding("node.kubelet_version_skew"; "high"; nodes_obj(.names);
         "Kubelet \(.v) is newer than the API server (\($server_git)), which the version skew policy does not support";
         [names_line(.names), "API server: \($server_git); kubelet: \(.v)"];
         ["The kubelet must never be newer than kube-apiserver: upgrade the control plane first, then the nodes. A newer kubelet may rely on API fields and behavior the API server does not have.",
          "Proposed (HUMAN-RUN): finish the control-plane upgrade, or replace these nodes with the control-plane version. Blast radius: pods on the replaced nodes are rescheduled. Rollback: keep the old node pool until the new one is healthy."];
         null)
     elif .d > .max then
       finding("node.kubelet_version_skew"; "high"; nodes_obj(.names);
         "Kubelet \(.v) is \(.d) minor versions older than the API server (\($server_git)); at most \(.max) are supported";
         [names_line(.names), "API server: \($server_git); kubelet: \(.v)",
          "Policy: the kubelet may be up to 3 minor versions older than kube-apiserver (2 for kubelets older than v1.25), and never newer"];
         ["Upgrade these nodes (usually by replacing the node pool) before the control plane is upgraded again; check what draining them would break with the k8s-pdb-drain-readiness skill."];
         null)
     else empty end] as $skewf
# kube-proxy version from the kube-proxy pod image (nodeInfo.kubeProxyVersion is deprecated).
| [$analyzed[] as $node | $node.metadata.name as $n | select($n | in_list($pod_nodes))
   | ([$npods[] | select(.spec.nodeName == $n and .metadata.namespace == "kube-system" and is_active_pod)
       | (.spec.containers // [])[] | select(.name == "kube-proxy" or ((.image // "") | test("/kube-proxy:"))) | .image] | first) as $img
   | select($img != null)
   | {name: $n, img: $img, v: ($img | image_version), kv: ($node.status.nodeInfo.kubeletVersion // "")}] as $kps
| [$kps | group_by([.v, .kv])[]
   | .[0] as $g | ($g.v | minor_of) as $p | ($g.kv | minor_of) as $k | map(.name) as $names
   | select($p != null)
   | (if $p.major == 1 and $p.minor < 25 then 2 else 3 end) as $max
   | ([(if $server != null and (($server | vnum) - ($p | vnum)) < 0 then "it is newer than the API server (\($server_git))" else empty end),
       (if $server != null and (($server | vnum) - ($p | vnum)) > $max then "it is \(($server | vnum) - ($p | vnum)) minor versions older than the API server (\($server_git)); at most \($max) are supported" else empty end),
       (if $k != null and ((($p | vnum) - ($k | vnum)) as $x | ($x > $max or $x < (0 - $max))) then "it is \((($p | vnum) - ($k | vnum)) as $x | if $x < 0 then 0 - $x else $x end) minor versions away from the kubelet (\($g.kv)); at most \($max) are supported" else empty end)]) as $why
   | select(($why | length) > 0)
   | finding("node.kube_proxy_version_skew"; "medium"; nodes_obj($names);
       "kube-proxy \($g.v) is outside the supported version skew: \($why | join("; "))";
       [names_line($names), "kube-proxy image: \($g.img)", "Kubelet: \($g.kv); API server: \($server_git // "unknown")"];
       ["kube-proxy must not be newer than kube-apiserver, may be up to 3 minor versions older (2 below v1.25), and must stay within 3 minor versions of the kubelet on the same node.",
        "Align the kube-proxy DaemonSet (or add-on) version with the control plane: kubectl get daemonset kube-proxy -n kube-system -o jsonpath='{.spec.template.spec.containers[0].image}'"];
       null)] as $kpf
| ($nodef + $skewf + $kpf)
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: null}) as $findings
| ($analyzed | map(select((node_condition("Ready").status // "Unknown") == "True")) | length) as $nready
| ($analyzed | map(select(.spec.unschedulable == true)) | length) as $ncordon
| [$analyzed[] | select(any((.spec.taints // [])[]; .key == "node-role.kubernetes.io/control-plane" or .key == "node-role.kubernetes.io/master")) | .metadata.name] as $cps
| {
    title: "Node pressure",
    findings: $findings,
    notes: (
      ["Analyzed \($analyzed | length) node(s)"
       + (if ($sel.total // 0) > ($analyzed | length) then " of \($sel.total) (problem nodes first, at most \($sel.max_nodes))" else "" end)
       + ": \($nready) Ready, \(($analyzed | length) - $nready) NotReady or Unknown, \($ncordon) cordoned."]
      + (if (($sel.missing // []) | length) > 0 then ["Not found: \($sel.missing | join(", "))."] else [] end)
      + (if ($analyzed | length) == 0 then []
         elif ($have_pods | not) then ["Pods on the nodes were not read, so requests, limits, evicted pod objects and kube-proxy versions were not checked."]
         elif ($analyzed | length) > ($pod_nodes | length) then ["Pods were read for \($pod_nodes | length) of \($analyzed | length) node(s) (at most \($sel.max_pod_nodes), problem nodes first); requests, limits and kube-proxy checks cover only those."]
         else [] end)
      + (if $have_metrics then [] else ["Node metrics (metrics.k8s.io) were not available, so actual CPU and memory usage was not compared with allocatable."] end)
      + (if $server == null then ["The API server version was not available, so kubelet and kube-proxy version skew was not checked."]
         else
           ["API server \($server_git). Kubelet versions: \([$kgroups[] | "\(.v) (\(.names | length) node(s))"] | join(", "))."]
           + [$kgroups[] | select(.d > 0 and .d <= .max)
              | "Kubelet \(.v) on \(.names[0:5] | join(", "))\(if (.names | length) > 5 then " and \((.names | length) - 5) more" else "" end) is \(.d) minor version(s) older than the API server: supported (at most \(.max)), but upgrade it before the control plane moves further ahead."]
           + (if ($sv.emulationMinor // null) != null and ($sv.emulationMinor != $sv.minor) then ["The API server emulates v\($sv.emulationMajor).\($sv.emulationMinor) (binary \($server_git)); skew was computed against the binary version."] else [] end)
           + (if $have_pods and ($pod_nodes | length) > 0 and ($kps | length) == 0 then ["No kube-proxy pod was found on the nodes whose pods were read (the cluster may use a kube-proxy replacement), so kube-proxy skew was not checked. nodeInfo.kubeProxyVersion is deprecated (empty since v1.33) and only ever repeated the kubelet version."] else [] end)
         end)
      + (if ($cps | length) > 0 then ["Taint node-role.kubernetes.io/control-plane:NoSchedule on \($cps[0:5] | join(", ")) is expected (it keeps ordinary workloads off control-plane nodes) and is not reported."] else [] end)
      + [$per[] | select(.c.pods_read)
         | .c as $c | .r as $r
         | "node/\($c.name): \(if $c.rs == "True" then "Ready" elif $c.rs == "False" then "NotReady" else "Unknown" end)\(if $c.node.spec.unschedulable == true then ", cordoned" else "" end), kubelet \($c.node.status.nodeInfo.kubeletVersion // "unknown"), \($r.pods) pod(s) of \($r.alloc_pods // "n/a"); CPU \(cpu_text($c; $r)); memory \(mem_text($c; $r))"]
      + (if ($findings | map(select(.severity != "info")) | length) == 0 and ($analyzed | length) > 0
         then ["No NotReady nodes, pressure conditions, recent evictions or unsupported version skew found."] else [] end))
  }
