# pending.jq - explain why pods are Pending, and find pods that were never created.
# Inputs (from pending-pods.sh via ro_report): $pods, $nodes, $all_pods, $events,
# $pvcs, $storageclasses, $resourcequotas, $limitranges, $priorityclasses,
# $deployments, $replicasets, $statefulsets, $now. Output: {title, findings, notes}.
# The scheduler message format is "0/N nodes are available: <count> <reason>, ...
# preemption: ..." (kube-scheduler FitError); reasons are matched by text.
include "_k8s";

# ------------------------------------------------------------ helpers ----

def node_ready: (node_condition("Ready").status // "") == "True";
def hard_taints: [(.spec.taints // [])[] | select(.effect == "NoSchedule" or .effect == "NoExecute")];
def taint_str: "\(.key)\(if (.value // "") != "" then "=\(.value)" else "" end):\(.effect)";
def is_cp_taint: (.key == "node-role.kubernetes.io/control-plane" or .key == "node-role.kubernetes.io/master");
def toleration_str:
  "\(.key // "*")\(if (.operator // "Equal") == "Exists" then " Exists" else "=\(.value // "")" end)\(if (.effect // "") != "" then ":\(.effect)" else "" end)";
def is_default_toleration:
  (.key == "node.kubernetes.io/not-ready" or .key == "node.kubernetes.io/unreachable") and .effect == "NoExecute" and .tolerationSeconds != null;
def cpu_mem($r): "\($r.cpu | human_cpu) CPU / \($r.mem | human_bytes)";
def cap(n): if length > n then .[0:n] + ["... \(length - n) more"] else . end;

def req_matches($labels):
  . as $r
  | ($labels[$r.key] // null) as $v
  | if $r.operator == "In" then $v != null and ((($r.values // []) | index($v)) != null)
    elif $r.operator == "NotIn" then $v == null or ((($r.values // []) | index($v)) == null)
    elif $r.operator == "Exists" then ($labels | has($r.key))
    elif $r.operator == "DoesNotExist" then ($labels | has($r.key) | not)
    elif $r.operator == "Gt" or $r.operator == "Lt" then
      ((($v // "") | tonumber?) // null) as $n
      | (((($r.values // [])[0] // "") | tonumber?) // null) as $w
      | $n != null and $w != null and (if $r.operator == "Gt" then $n > $w else $n < $w end)
    else false
    end;
def term_matches($node):
  ($node.metadata.labels // {}) as $l
  | {"metadata.name": $node.metadata.name} as $f
  | (((.matchExpressions // []) | length) + ((.matchFields // []) | length)) > 0
    and ((.matchExpressions // []) | all(req_matches($l)))
    and ((.matchFields // []) | all(req_matches($f)));
def terms_match($terms; $node): any(($terms // [])[]; term_matches($node));
def req_str: "\(.key) \(.operator)\(if (.values // []) | length > 0 then " [\(.values | join(", "))]" else "" end)";

def node_alloc:
  {cpu: (((.status.allocatable.cpu // null) | cpu_milli) // 0),
   mem: (((.status.allocatable.memory // null) | mem_bytes) // 0),
   pods: (((.status.allocatable.pods // "0") | tonumber?) // 0)};

def usage_by_node($pods):
  reduce ($pods[] | select(.spec.nodeName != null and is_active_pod)) as $p ({};
    ($p | pod_requests) as $r
    | ($p.spec.nodeName) as $n
    | .[$n] = {cpu: ((.[$n].cpu // 0) + $r.cpu), mem: ((.[$n].mem // 0) + $r.mem), pods: ((.[$n].pods // 0) + 1)});

def host_ports: [(.spec.containers // [])[] | (.ports // [])[] | select((.hostPort // 0) > 0) | "\(.hostPort)/\(.protocol // "TCP")"];

# --------------------------------------------------- scheduler message ----

def reason_category:
  if test("^Insufficient |^Too many pods") then "resources"
  elif test("untolerated taint|had taint|taints that the pod didn't tolerate") then "taint"
  elif test("node affinity/selector|scheduler-enforced node affinity|pod affinity terms conflict") then "node_affinity"
  elif test("were unschedulable") then "unschedulable"
  elif test("free ports") then "host_port"
  elif test("topology spread") then "topology_spread"
  elif test("pod affinity rules|anti-affinity rules") then "pod_affinity"
  elif test("persistentvolumeclaim|persistent ?volume|volume node affinity|free storage|non-existent pv|volume count|volume zone"; "i") then "volume"
  elif test("Preemption is not helpful|No preemption victims") then "preemption"
  else "other"
  end;

# "0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 Insufficient cpu. preemption: ..."
# -> {total, reasons: [{count, reason, category}], preemption}
def parse_sched:
  if . == null or . == "" then null
  else
    ((capture("^(?<head>.*?)(?: (?<pre>preemption: .*))?$"; "s")) // {head: ., pre: null}) as $parts
    | (($parts.head | capture("^0/(?<total>[0-9]+) nodes are available:(?<rest>.*)$"; "s")) // null) as $m
    | if $m == null then {total: null, reasons: [{count: null, reason: $parts.head, category: ($parts.head | reason_category)}], preemption: $parts.pre}
      else
        ($m.total | tonumber) as $total
        | (($m.rest // "") | sub("^ +"; "") | sub("[. ]+$"; "")) as $body
        | [$body | match("(?:^|, )([0-9]+) (.+?)(?=, [0-9]+ |$)"; "g") | {count: (.captures[0].string | tonumber), reason: .captures[1].string}] as $rs
        | {total: $total,
           reasons: ((if ($rs | length) > 0 then $rs elif $body != "" then [{count: $total, reason: $body}] else [] end)
                     | map(. + {category: (.reason | reason_category)})),
           preemption: $parts.pre}
      end
  end;

# --------------------------------------------- per-node cross-check ----

# First failing check for $pod on a node, in the scheduler's filter order.
def node_check($pod; $free; $req):
  . as $n
  | ($n | hard_taints | map(select(. as $t | (taint_tolerated($pod.spec.tolerations) | not)))) as $untol
  | ($n.metadata.labels // {}) as $l
  | if ($n.spec.unschedulable // false) and ([{key: "node.kubernetes.io/unschedulable", effect: "NoSchedule"} | taint_tolerated($pod.spec.tolerations)] | .[0] | not) then {node: $n.metadata.name, category: "unschedulable", detail: "cordoned"}
    elif ($untol | length) > 0 then {node: $n.metadata.name, category: "taint", detail: ($untol | map(taint_str) | join(", ")), cp: ($untol | all(is_cp_taint))}
    elif ((($pod.spec.nodeSelector // {}) | to_entries | all(. as $e | $l[$e.key] == $e.value)) | not)
         or (($pod.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // null) as $t
             | $t != null and (terms_match($t; $n) | not)) then {node: $n.metadata.name, category: "node_affinity", detail: "labels do not match"}
    elif ($n | node_ready | not) then {node: $n.metadata.name, category: "not_ready", detail: "node is not Ready"}
    elif ($free[$n.metadata.name] // null) == null then {node: $n.metadata.name, category: "unknown", detail: "usage not captured"}
    else
      $free[$n.metadata.name] as $f
      | [(if $req.cpu > $f.cpu then "Insufficient cpu (free \($f.cpu | human_cpu), needs \($req.cpu | human_cpu))" else empty end),
         (if $req.mem > $f.mem then "Insufficient memory (free \($f.mem | human_bytes), needs \($req.mem | human_bytes))" else empty end),
         (if $f.pods < 1 then "Too many pods" else empty end)] as $short
      | if ($short | length) > 0 then {node: $n.metadata.name, category: "resources", detail: ($short | join(", "))}
        else {node: $n.metadata.name, category: "fits", detail: "free \(cpu_mem($f)), \($f.pods) pod slot(s)"}
        end
    end;

# ------------------------------------------------------------ pending ----

def pending_findings($p; $ctx):
  ($p | pod_ref) as $ref
  | $p.metadata.namespace as $ns
  | ($p | pod_requests) as $req
  | [$ctx.events[] | events_for("Pod"; $ns; $p.metadata.name)] as $pevs
  | (((($p.status.conditions // []) | map(select(.type == "PodScheduled")) | .[0]) // null)) as $cond
  | ([$pevs[] | select(.reason == "FailedScheduling")] | max_by(event_time) // null) as $fsev
  | (if ($cond.reason // "") == "Unschedulable" and ($cond.message // "") != "" then $cond.message else ($fsev.message // null) end) as $msg
  | ($msg | parse_sched) as $parsed
  | [$ctx.nodes[] | node_check($p; $ctx.free; $req)] as $checks
  | ([$parsed.reasons[]? | .category] | unique) as $cats_msg
  | ($cats_msg | map(select(. != "taint" and . != "preemption"))) as $cats_other
  | (if $parsed == null then ([$checks[] | select(.category != "fits" and .category != "unknown") | .category] | unique) else $cats_msg end) as $cats
  | ([$checks[] | select(.category == "taint")] | length > 0 and all(.[]; .cp)) as $cp_only_taint
  | (["Scheduler: \($msg // "no FailedScheduling message yet")"]
     + [$checks[] | "Computed for \(.node): \(if .category == "fits" then "fits (\(.detail))" else "\(.category): \(.detail)" end)"] | cap(8)) as $base_ev
  | "Priority: \($p.spec.priority // 0)\(if $p.spec.priorityClassName then " (PriorityClass \($p.spec.priorityClassName))" else " (no PriorityClass)" end), preemptionPolicy: \($p.spec.preemptionPolicy // "PreemptLowerPriority")\(if $parsed.preemption then "; \($parsed.preemption)" else "" end)" as $prio_ev
  | (if ($p.spec.nodeName // "") != "" then
       [{id: "pending.scheduled_not_started", severity: "medium", object: $ref,
         title: "Pod is already scheduled to \($p.spec.nodeName); it is Pending because its containers have not started",
         evidence: [(($p.status.containerStatuses // [])[] | "Container \(.name): \(.state | keys | .[0] // "unknown")\(if .state.waiting.reason then " (\(.state.waiting.reason))" else "" end)")],
         next_steps: ["This is not a scheduling problem: image pulls, volume mounts or init containers hold it. Run the k8s-crashloop-triage skill."],
         route_to: "k8s-crashloop-triage"}]
     elif (($p.spec.schedulingGates // []) | length) > 0 then
       [{id: "pending.scheduling_gated", severity: "medium", object: $ref,
         title: "Pod has scheduling gates, so the scheduler does not consider it yet",
         evidence: ["schedulingGates: \($p.spec.schedulingGates | map(.name) | join(", "))", "PodScheduled: \($cond.reason // "n/a") \($cond.message // "")"],
         next_steps: ["The controller that added the gate (queueing, quota or provisioning system) must remove it; find it from the gate name and check its logs.",
                      "Removing a gate by hand bypasses that controller; leave it to the owner of the gate."],
         route_to: null}]
     else
       [(if ($cats | index("resources")) != null then
          ($ctx.nodes | map(node_alloc) | {cpu: (map(.cpu) | max // 0), mem: (map(.mem) | max // 0)}) as $maxalloc
          | ([$parsed.reasons[]? | select(.category == "resources") | "\(.count) node(s): \(.reason)"]) as $rl
          | {id: "pending.insufficient_resources", severity: "high", object: $ref,
             title: "No node has enough free \(if ($rl | length) > 0 then ([$parsed.reasons[] | select(.category == "resources") | .reason | sub("^Insufficient "; "")] | unique | join(" and ")) else "resources" end) for the pod's requests",
             evidence: ($base_ev[0:1] + $rl + ["Pod requests \(cpu_mem($req))", $prio_ev]
               + (if $req.cpu > $maxalloc.cpu or $req.mem > $maxalloc.mem then ["The request exceeds the allocatable resources of every node (largest: \(cpu_mem($maxalloc))): no node can ever fit it"] else [] end)
               + ($ctx.lrdefault[$p.metadata.name] // [])
               + $base_ev[1:]),
             next_steps: (["Lower the request if the workload does not need it, or add nodes with enough allocatable capacity.",
                          "If a cluster autoscaler runs, check its events on the pod (NotTriggerScaleUp / TriggeredScaleUp): kubectl get events -n \($ns) --field-selector involvedObject.name=\($p.metadata.name)",
                          "See what holds the capacity: kubectl describe node <node> (Allocated resources)"]
               + (($p | owner_workload) as $o
                  | if $o != null and ($o.kind == "Deployment" or $o.kind == "StatefulSet") then
                      ["Proposed (HUMAN-RUN), only if the workload really needs less: kubectl set resources \($o.kind | ascii_downcase)/\($o.name) -n \($ns) -c \($p.spec.containers[0].name) --requests=cpu=<smaller>,memory=<smaller> (better: change the manifest in source control). Blast radius: a rolling restart of every replica. Rollback: kubectl rollout undo \($o.kind | ascii_downcase)/\($o.name) -n \($ns)"]
                    else [] end)),
             route_to: null}
        else empty end),
        (if ($cats | index("node_affinity")) != null then
           ($p.spec.nodeSelector // {}) as $sel
           | {id: "pending.node_selector_mismatch", severity: "high", object: $ref,
              title: "No node matches the pod's nodeSelector or required node affinity",
              evidence: ($base_ev[0:1]
                + [$sel | to_entries[] | . as $e | "nodeSelector \($e.key)=\($e.value): \([$ctx.nodes[] | select((.metadata.labels // {})[$e.key] == $e.value)] | length) node(s) match; values on nodes: \([$ctx.nodes[] | (.metadata.labels // {})[$e.key] // empty] | unique | if length == 0 then "label not set on any node" else join(", ") end)"]
                + [($p.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // [])[] | "Required node affinity term: \([(.matchExpressions // [])[], (.matchFields // [])[] | req_str] | join(", "))"]
                + $base_ev[1:]),
              next_steps: ["Compare with the labels that exist: kubectl get nodes --show-labels",
                           "Fix the selector or affinity in the workload's manifest, or label the intended nodes (a node change for a human, in source control or with kubectl label)."],
              route_to: null}
         else empty end),
        (if ($cats | index("taint")) != null and (($cats_other | length) == 0 or ($cp_only_taint | not)) then
           {id: "pending.untolerated_taint", severity: "high", object: $ref,
            title: "Nodes carry taints the pod does not tolerate\(if $cp_only_taint then " (only control-plane nodes are left)" else "" end)",
            evidence: ($base_ev[0:1]
              + [$checks[] | select(.category == "taint") | "Node \(.node): \(.detail)"]
              + ["Pod tolerations (besides the defaults): \([($p.spec.tolerations // [])[] | select(is_default_toleration | not) | toleration_str] | if length == 0 then "none" else join("; ") end)"]),
            next_steps: ["Add a matching toleration only if the pod is meant for those nodes (dedicated pools); otherwise the pod needs untainted nodes."],
            route_to: null}
         else empty end),
        (if ($cats | index("unschedulable")) != null then
           {id: "pending.nodes_cordoned", severity: (if ($cats_other | map(select(. != "unschedulable")) | length) == 0 then "high" else "medium" end), object: $ref,
            title: "Some nodes are cordoned (spec.unschedulable)",
            evidence: ($base_ev[0:1] + ["Cordoned nodes: \([$ctx.nodes[] | select(.spec.unschedulable // false) | .metadata.name] | join(", "))"]),
            next_steps: ["Check whether a drain or maintenance is in progress (k8s-pdb-drain-readiness); uncordoning is a human decision once it is done."],
            route_to: null}
         else empty end),
        (if ($cats | index("host_port")) != null then
           ($p | host_ports) as $hp
           | {id: "pending.host_port_conflict", severity: "high", object: $ref,
              title: "The pod's hostPort is already taken on the candidate nodes",
              evidence: ($base_ev[0:1] + ["Pod hostPorts: \($hp | join(", "))"]
                + [$ctx.allpods[] | select(.spec.nodeName != null and is_active_pod) | . as $o | ($o | host_ports) as $ohp
                   | select(any($ohp[]; . as $x | ($hp | index($x)) != null)) | "Used on \($o.spec.nodeName) by \($o.metadata.namespace)/\($o.metadata.name)"] | cap(6)),
              next_steps: ["Drop hostPort unless it is required (use a Service), or run at most one such pod per node (a DaemonSet)."],
              route_to: null}
         else empty end),
        (if ($cats | index("topology_spread")) != null then
           {id: "pending.topology_spread", severity: "high", object: $ref,
            title: "Topology spread constraints cannot be satisfied",
            evidence: ($base_ev[0:1]
              + [($p.spec.topologySpreadConstraints // [])[] | . as $c
                 | "Constraint: topologyKey=\($c.topologyKey) maxSkew=\($c.maxSkew) whenUnsatisfiable=\($c.whenUnsatisfiable // "DoNotSchedule"); nodes without the label: \([$ctx.nodes[] | select(((.metadata.labels // {}) | has($c.topologyKey)) | not) | .metadata.name] | if length == 0 then "none" else join(", ") end)"]),
            next_steps: ["Label every node with the topology key, raise maxSkew, or use whenUnsatisfiable: ScheduleAnyway if spreading is a preference."],
            route_to: null}
         else empty end),
        (if ($cats | index("pod_affinity")) != null then
           {id: "pending.pod_affinity", severity: "high", object: $ref,
            title: "Pod affinity or anti-affinity rules exclude every node",
            evidence: ($base_ev[0:1] + [$parsed.reasons[]? | select(.category == "pod_affinity") | "\(.count) node(s): \(.reason)"]),
            next_steps: ["Required anti-affinity on kubernetes.io/hostname allows one pod per node: more replicas than nodes stay Pending. Use preferred rules or topology spread instead."],
            route_to: null}
         else empty end),
        ([$parsed.reasons[]? | select(.category == "other")] as $other
         | if ($other | length) > 0 then
             {id: "pending.unschedulable", severity: "high", object: $ref,
              title: "The scheduler rejects the pod: \($other | map(.reason) | join("; "))",
              evidence: $base_ev, next_steps: ["Read the full message: kubectl describe pod \($p.metadata.name) -n \($ns)"], route_to: null}
           else empty end),
        # ---- volumes (independent of the message)
        ([($p.spec.volumes // [])[] | if .persistentVolumeClaim != null then .persistentVolumeClaim.claimName elif .ephemeral != null then "\($p.metadata.name)-\(.name)" else empty end][] as $claim
         | ($ctx.pvcmap[$claim] // null) as $pvc
         | ($pvc.spec.storageClassName // null) as $scn
         | (if $scn == null then ($ctx.defaultsc // null) else ($ctx.scmap[$scn] // null) end) as $sc
         | ([$ctx.events[] | events_for("PersistentVolumeClaim"; $ns; $claim) | select(.type == "Warning")] | max_by(event_time) // null) as $pvcev
         | if $pvc == null then
             {id: "pending.pvc_not_found", severity: "high", object: $ref,
              title: "The pod references PersistentVolumeClaim \($claim), which does not exist",
              evidence: ($base_ev[0:1] + ["Claim \($ns)/\($claim): not found"]),
              next_steps: ["Create the claim or fix claimName in the pod template (a StatefulSet creates its claims from volumeClaimTemplates)."], route_to: null}
           elif ($pvc.status.phase // "Pending") == "Bound" then
             (if ($cats | index("volume")) != null then
                {id: "pending.volume_node_conflict", severity: "high", object: $ref,
                 title: "Claim \($claim) is bound to a volume that the candidate nodes cannot reach",
                 evidence: ($base_ev[0:1] + [$parsed.reasons[] | select(.category == "volume") | "\(.count) node(s): \(.reason)"] + ["Claim \($claim) is Bound to \($pvc.spec.volumeName)"]),
                 next_steps: ["Check the volume's node affinity (zone or node): kubectl get pv \($pvc.spec.volumeName) -o yaml; the pod can only run where the volume is."], route_to: null}
              else empty end)
           elif $scn != null and $scn != "" and $sc == null then
             {id: "pending.storageclass_missing", severity: "high", object: $ref,
              title: "Claim \($claim) asks for StorageClass \"\($scn)\", which does not exist, so it is never provisioned",
              evidence: ($base_ev[0:1] + ["Claim \($ns)/\($claim): Pending, storageClassName=\($scn)",
                         "StorageClasses in the cluster: \($ctx.scnames | if length == 0 then "none" else join(", ") end)"]
                + (if $pvcev then ["Claim event: \($pvcev.reason): \($pvcev.message)"] else [] end)),
              next_steps: ["Point storageClassName at an existing class (claims are immutable: recreate the claim), or have the cluster owner create the class."], route_to: null}
           elif $sc == null then
             {id: "pending.pvc_unbound", severity: "high", object: $ref,
              title: "Claim \($claim) is Pending and no default StorageClass exists to provision it",
              evidence: ($base_ev[0:1] + ["Claim \($ns)/\($claim): Pending, storageClassName \(if $scn == "" then "\"\" (static binding only)" else "unset" end)"]
                + (if $pvcev then ["Claim event: \($pvcev.reason): \($pvcev.message)"] else [] end)),
              next_steps: ["Set storageClassName on the claim, mark a StorageClass as default, or create a matching PersistentVolume."], route_to: null}
           elif ($sc.volumeBindingMode // "Immediate") == "WaitForFirstConsumer" and ($cats | index("volume")) == null then
             empty
           else
             {id: "pending.pvc_unbound", severity: "high", object: $ref,
              title: "Claim \($claim) cannot be bound or provisioned (StorageClass \($sc.metadata.name), provisioner \($sc.provisioner))",
              evidence: ($base_ev[0:1] + ["Claim \($ns)/\($claim): Pending, volumeBindingMode=\($sc.volumeBindingMode // "Immediate")"]
                + [$parsed.reasons[]? | select(.category == "volume") | "\(.count) node(s): \(.reason)"]
                + (if $pvcev then ["Claim event: \($pvcev.reason): \($pvcev.message)"] else [] end)),
              next_steps: ["Check the provisioner for this class (its controller logs) and the claim: kubectl describe pvc \($claim) -n \($ns)"], route_to: null}
           end),
        # ---- cluster autoscaler and preemption
        ([$pevs[] | select(.reason == "NotTriggerScaleUp" or .reason == "TriggeredScaleUp")] | max_by(event_time) // null) as $ca
        | (if $ca != null and $ca.reason == "NotTriggerScaleUp" then
             {id: "pending.autoscaler_no_scale_up", severity: "medium", object: $ref,
              title: "The cluster autoscaler will not add a node for this pod",
              evidence: ["Event (x\($ca | event_count)): \($ca.message)"],
              next_steps: ["The message names each node group's reason (max size reached, the pod would not fit a new node, selector or taint mismatch); fix the pod's requests or constraints, or the node group limits."],
              route_to: null}
           elif $ca != null then
             {id: "pending.autoscaler_scale_up", severity: "info", object: $ref,
              title: "The cluster autoscaler is adding a node for this pod",
              evidence: ["Event: \($ca.message)"], next_steps: ["Wait for the new node to become Ready; the pod should schedule then."], route_to: null}
           else empty end),
        (if ($p.status.nominatedNodeName // "") != "" then
           {id: "pending.preemption_in_progress", severity: "info", object: $ref,
            title: "The scheduler is preempting lower-priority pods on \($p.status.nominatedNodeName) for this pod",
            evidence: [$prio_ev], next_steps: ["Wait for the victims to terminate."], route_to: null}
         else empty end)
       ] as $fl
       | if ($fl | map(select(.severity != "info")) | length) == 0 and $msg == null then
           $fl + [{id: "pending.not_yet_scheduled", severity: "info", object: $ref,
                   title: "The scheduler has not reported a decision for this pod yet",
                   evidence: $base_ev, next_steps: ["Re-run in a minute; check that a scheduler named \($p.spec.schedulerName // "default-scheduler") is running."], route_to: null}]
         else $fl end
     end);

# --------------------------------------------------- never created ----

def create_failure($msg):
  if ($msg | test("exceeded quota")) then
    (($msg | capture("exceeded quota: (?<quota>[^,]+), requested: (?<requested>.*?), used: (?<used>.*?), limited: (?<limited>.*)$")) // {}) as $q
    | {id: "pending.quota_exceeded", quota: ($q.quota // null),
       title: "Pods cannot be created: ResourceQuota \($q.quota // "?") is used up",
       extra: (if $q.quota then ["Requested \($q.requested // ""), used \($q.used // ""), limit \($q.limited // "")"] else [] end),
       next: ["Free quota (scale down or delete unused workloads) or ask the namespace owner to raise the quota; the controller retries on its own once there is room.",
              "Proposed (HUMAN-RUN), by the namespace owner: raise spec.hard of ResourceQuota \($q.quota // "<quota>") in source control (or kubectl edit resourcequota \($q.quota // "<quota>") -n <namespace>). Blast radius: the namespace can consume more cluster capacity. Rollback: restore the previous spec.hard values."]}
  elif ($msg | test("failed quota: .*must specify")) then
    {id: "pending.quota_requires_resources", quota: (($msg | capture("failed quota: (?<q>[^:]+):") | .q) // null),
     title: "Pods cannot be created: the namespace quota requires requests/limits the pod template does not set",
     extra: [], next: ["Set the named requests and limits on every container, or add a LimitRange with defaults."]}
  elif ($msg | test("usage per (Container|Pod|PersistentVolumeClaim) is|limit to request ratio")) then
    {id: "pending.limitrange_rejected", quota: null,
     title: "Pods cannot be created: a LimitRange rejects the pod's requests or limits",
     extra: [], next: ["Bring the container requests and limits within the LimitRange shown in the evidence, or ask the namespace owner to change it."]}
  else
    {id: "pending.create_rejected", quota: null,
     title: "Pods cannot be created: the API server rejects them",
     extra: [], next: ["Read the message: admission webhooks, Pod Security or a missing ServiceAccount are common causes."]}
  end;

def never_created($ctx):
  [ ($ctx.rss[], $ctx.stss[]) as $w
    | $w.metadata.namespace as $ns
    | ($w.spec.replicas // 1) as $want
    | ($w.status.replicas // 0) as $have
    | select($want > $have)
    | ([$ctx.events[] | events_for($w.kind; $ns; $w.metadata.name) | select(.reason == "FailedCreate")] | max_by(event_time) // null) as $ev
    | (((($w.status.conditions // []) | map(select(.type == "ReplicaFailure" and .status == "True")) | .[0]) // null)) as $cond
    | select($ev != null or $cond != null)
    | ($ev.message // $cond.message) as $msg
    | create_failure($msg) as $cf
    | ((($w.metadata.ownerReferences // []) | map(select(.kind == "Deployment")) | .[0].name) // null) as $deploy
    | {id: $cf.id, severity: "high",
       object: (if $deploy != null then "deployment/\($ns)/\($deploy)" else "\($w.kind | ascii_downcase)/\($ns)/\($w.metadata.name)" end),
       title: $cf.title,
       evidence: (["\($w.kind) \($w.metadata.name): \($have) of \($want) pod(s) exist"]
         + ["\(if $ev != null then "FailedCreate event (x\($ev | event_count))" else "ReplicaFailure condition" end): \($msg)"]
         + $cf.extra
         + [$ctx.quotas[] | select($cf.quota == null or .metadata.name == $cf.quota) | . as $q
            | "ResourceQuota \($q.metadata.name): \([($q.status.hard // {}) | to_entries[] | "\(.key) \($q.status.used[.key] // "0")/\(.value)"] | join(", "))"]
         + (if $cf.id == "pending.limitrange_rejected" then [$ctx.limitranges[] | "LimitRange \(.metadata.name): \([(.spec.limits // [])[] | "\(.type) max=\(.max // {} | tojson) min=\(.min // {} | tojson)"] | join("; "))"] else [] end)),
       next_steps: ($cf.next + ["Check: kubectl describe \($w.kind | ascii_downcase) \($w.metadata.name) -n \($ns)"]),
       route_to: null}
  ];

# ---------------------------------------------------------------- main ----

($pods[0] | items) as $allpods
| ($nodes[0] | items) as $allnodes
| ($all_pods[0] | items) as $placed
| ($storageclasses[0] | items) as $scs
| {nodes: $allnodes, allpods: $placed, events: ($events[0] | items),
   free: (usage_by_node($placed) as $u
          | $allnodes | map(select(node_ready) | . as $n | (node_alloc) as $a | ($u[$n.metadata.name] // {cpu: 0, mem: 0, pods: 0}) as $x
            | {key: $n.metadata.name, value: {cpu: ($a.cpu - $x.cpu), mem: ($a.mem - $x.mem), pods: ($a.pods - $x.pods)}}) | from_entries),
   pvcmap: ($pvcs[0] | items | map({key: .metadata.name, value: .}) | from_entries),
   scmap: ($scs | map({key: .metadata.name, value: .}) | from_entries),
   scnames: ($scs | map(.metadata.name) | sort),
   defaultsc: ([$scs[] | select((.metadata.annotations // {})["storageclass.kubernetes.io/is-default-class"] == "true")] | .[0]),
   quotas: ($resourcequotas[0] | items), limitranges: ($limitranges[0] | items),
   rss: ($replicasets[0] | items), stss: ($statefulsets[0] | items),
   lrdefault: ([($limitranges[0] | items)[] | (.spec.limits // [])[] | select(.type == "Container" and .defaultRequest != null) | .defaultRequest] as $defs
               | $allpods | map({key: .metadata.name, value: (. as $p | [($p.spec.containers // [])[] | . as $c
                   | select(any($defs[]; (.cpu // null) != null and .cpu == ($c.resources.requests.cpu // null)) or any($defs[]; (.memory // null) != null and .memory == ($c.resources.requests.memory // null)))
                   | "Container \($c.name) requests match a LimitRange defaultRequest, so they may have been defaulted rather than chosen"])}) | from_entries)}
  as $ctx
| [$allpods[] | select(.status.phase == "Pending")] as $pending
| ([$pending[] | . as $p | pending_findings($p; $ctx) | .[]] + never_created($ctx))
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: null}) as $findings
| {
    title: "Pending pod scheduling",
    findings: $findings,
    notes: (["Checked \($pending | length) Pending pod(s) against \($allnodes | length) node(s); \($findings | map(select(.severity != "info")) | map(.object) | unique | length) object(s) need attention."]
      + [$allpods[] | select(.status.phase != "Pending") | "Pod \(.metadata.name) is \(.status.phase // "unknown"), not Pending."]
      + (if $all_pods[0] == null then ["Pods on nodes could not be listed, so free capacity per node is unknown."] else [] end)
      + (if ($pending | length) == 0 and ($findings | length) == 0 then ["No Pending pods and no workloads with pods that failed to be created."] else [] end))
  }
