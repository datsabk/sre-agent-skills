# drain.jq - would draining these nodes block, or cause an outage?
# Inputs (from drain-readiness.sh via ro_report): $nodes, $node_pods, $pdbs,
# $replicasets, $deployments, $statefulsets, $pvcs, $pvs, $drain_scope, $now.
# Output: {title, findings, notes} (common report schema, see _render.jq).
# The rules follow kubectl drain (filters: DaemonSet, mirror, emptyDir, no
# controller) and the eviction API (one PDB per pod, disruptionsAllowed,
# unhealthyPodEvictionPolicy, Pending pods ignore PDBs).
include "_k8s";

# terminationGracePeriodSeconds above this is reported as slow to drain.
def long_grace_seconds: 300;

# ------------------------------------------------------------ helpers ----

def node_ready: (node_condition("Ready").status // "") == "True";
def node_schedulable: node_ready and ((.spec.unschedulable // false) | not);
def hard_taints: [(.spec.taints // [])[] | select(.effect == "NoSchedule" or .effect == "NoExecute")];
def taint_str: "\(.key)\(if (.value // "") != "" then "=\(.value)" else "" end):\(.effect)";
def toleration_str:
  "\(.key // "*")\(if (.operator // "Equal") == "Exists" then " Exists" else "=\(.value // "")" end)\(if (.effect // "") != "" then ":\(.effect)" else "" end)";
# The DefaultTolerationSeconds admission plugin adds these to every pod.
def is_default_toleration:
  (.key == "node.kubernetes.io/not-ready" or .key == "node.kubernetes.io/unreachable") and .effect == "NoExecute" and .tolerationSeconds != null;
def ns_name: "\(.metadata.namespace)/\(.metadata.name)";

# kubectl drain uses the controller owner reference (controller: true).
def controller_ref: ((.metadata.ownerReferences // []) | map(select(.controller == true)) | .[0]) // null;
def is_mirror: ((.metadata.annotations // {}) | has("kubernetes.io/config.mirror"));
def is_daemonset_pod: controller_ref as $c | $c != null and $c.kind == "DaemonSet";
def is_finished: (.status.phase == "Succeeded" or .status.phase == "Failed");
def pod_is_ready: (((.status.conditions // []) | map(select(.type == "Ready")) | .[0].status) // "") == "True";
def emptydirs: [(.spec.volumes // [])[] | select(.emptyDir != null) | .name];
def cpu_mem($r): "\($r.cpu | human_cpu) CPU / \($r.mem | human_bytes)";

# One NodeSelectorRequirement against a label (or field) map.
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

# A NodeSelectorTerm (input) against a node. An empty term matches nothing.
def term_matches($node):
  ($node.metadata.labels // {}) as $l
  | {"metadata.name": $node.metadata.name} as $f
  | (((.matchExpressions // []) | length) + ((.matchFields // []) | length)) > 0
    and ((.matchExpressions // []) | all(req_matches($l)))
    and ((.matchFields // []) | all(req_matches($f)));

# NodeSelectorTerms are ORed.
def terms_match($terms; $node): any(($terms // [])[]; term_matches($node));

def req_str: "\(.key) \(.operator)\(if (.values // []) | length > 0 then " [\(.values | join(", "))]" else "" end)";

# Placement constraints of a pod (input) on $node: nodeSelector, required node
# affinity, and NoSchedule/NoExecute taints.
def fits_constraints($node):
  . as $p
  | ($node.metadata.labels // {}) as $l
  | (($p.spec.nodeSelector // {}) | to_entries | all(. as $e | $l[$e.key] == $e.value))
    and (($p.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // null) as $t
         | if $t == null then true else terms_match($t; $node) end)
    and (($node | hard_taints) | all(taint_tolerated($p.spec.tolerations)));

def pinning_desc:
  ([(.spec.nodeSelector // {}) | to_entries[] | "nodeSelector \(.key)=\(.value)"]
   + [(.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // [])[]
      | "required node affinity: \([(.matchExpressions // [])[], (.matchFields // [])[] | req_str] | join(", "))"]);

def node_alloc:
  {cpu: (((.status.allocatable.cpu // null) | cpu_milli) // 0),
   mem: (((.status.allocatable.memory // null) | mem_bytes) // 0),
   pods: (((.status.allocatable.pods // "0") | tonumber?) // 0)};

# Requests of active pods per node name: {node: {cpu, mem, pods}}.
def usage_by_node($pods):
  reduce ($pods[] | select(.spec.nodeName != null and is_active_pod)) as $p ({};
    ($p | pod_requests) as $r
    | ($p.spec.nodeName) as $n
    | .[$n] = {cpu: ((.[$n].cpu // 0) + $r.cpu), mem: ((.[$n].mem // 0) + $r.mem), pods: ((.[$n].pods // 0) + 1)});

# PodDisruptionBudgets selecting a pod (policy/v1: an empty selector selects
# every pod in the namespace, a null selector none).
def pdbs_for($pdbs):
  . as $p
  | [$pdbs[] | select(.metadata.namespace == $p.metadata.namespace and (.spec.selector | selector_matches($p.metadata.labels)))];

def pdb_desc:
  "PodDisruptionBudget \(.metadata.name): "
  + (if .spec.minAvailable != null then "minAvailable=\(.spec.minAvailable)" elif .spec.maxUnavailable != null then "maxUnavailable=\(.spec.maxUnavailable)" else "no minAvailable/maxUnavailable" end)
  + ", disruptionsAllowed=\(.status.disruptionsAllowed // 0), currentHealthy=\(.status.currentHealthy // 0), desiredHealthy=\(.status.desiredHealthy // 0), expectedPods=\(.status.expectedPods // 0)"
  + ", unhealthyPodEvictionPolicy=\(.spec.unhealthyPodEvictionPolicy // "IfHealthyBudget (default)")";

def selector_desc:
  if . == null then "none (selects no pods)"
  elif (((.matchLabels // {}) | length) + ((.matchExpressions // []) | length)) == 0 then "{} (every pod in the namespace)"
  else ([(.matchLabels // {}) | to_entries[] | "\(.key)=\(.value)"] + [(.matchExpressions // [])[] | req_str]) | join(", ")
  end;

# Controlling workload with its desired replicas: {kind, name, replicas}, or null.
def workload_of($maps):
  . as $p
  | owner_workload as $o
  | controller_ref as $c
  | "\($p.metadata.namespace)/" as $pre
  | if $o == null or $c == null then null
    elif $o.kind == "Deployment" then
      ($maps.deploy[$pre + $o.name] // null) as $d
      | {kind: "Deployment", name: $o.name,
         replicas: (if $d != null then ($d.spec.replicas // 1) else ($maps.rs[$pre + $c.name].spec.replicas // null) end)}
    elif $o.kind == "StatefulSet" then {kind: "StatefulSet", name: $o.name, replicas: ($maps.sts[$pre + $o.name].spec.replicas // null)}
    elif $o.kind == "ReplicaSet" then {kind: "ReplicaSet", name: $o.name, replicas: ($maps.rs[$pre + $o.name].spec.replicas // null)}
    else {kind: $o.kind, name: $o.name, replicas: null}
    end;

def wl_ref: "\(.kind | ascii_downcase)/\(.name)";

# PersistentVolumes behind a pod's claims (including generic ephemeral volumes).
def pod_volumes($pvcmap; $pvmap):
  . as $p
  | [(.spec.volumes // [])[]
     | (if .persistentVolumeClaim != null then .persistentVolumeClaim.claimName
        elif .ephemeral != null then "\($p.metadata.name)-\(.name)"
        else empty end) as $claim
     | ($pvcmap["\($p.metadata.namespace)/\($claim)"] // null) as $pvc
     | {claim: $claim, pv: ($pvmap[($pvc.spec.volumeName // "")] // null)}
     | select(.pv != null)];

def pv_terms: .spec.nodeAffinity.required.nodeSelectorTerms // null;
def pv_kind: if .spec.local != null then "local volume \(.spec.local.path // "")" elif .spec.hostPath != null then "hostPath \(.spec.hostPath.path // "")" else "volume with node affinity" end;

# ------------------------------------------------------------ per node ----

def analyze_node($node; $allnodes; $nodemap; $npods; $allpdbs; $maps; $pvcmap; $pvmap; $usage; $inspected):
  $node.metadata.name as $tn
  | [$npods[] | select(.spec.nodeName == $tn)] as $here
  | [$here[] | select(is_finished | not) | select(.metadata.deletionTimestamp == null)] as $active
  | [$active[] | select(is_daemonset_pod)] as $ds
  | [$active[] | select((is_daemonset_pod | not) and is_mirror)] as $mirror
  | [$active[] | select((is_daemonset_pod | not) and (is_mirror | not))] as $evict
  | [$here[] | select(is_finished | not) | select(.metadata.deletionTimestamp != null)] as $terminating
  | [$allnodes[] | select(.metadata.name != $tn and node_schedulable)] as $others
  | [$others[] | .metadata.name | select(. as $n | ($inspected | index($n)) != null)] as $others_inspected
  # One entry per pod the drain evicts.
  | [$evict[] | . as $p
      | ($p | workload_of($maps)) as $wl
      | ($p | pod_volumes($pvcmap; $pvmap) | map(select((.pv | pv_terms) != null))) as $bound
      | [$bound[] | . as $b | select(([$others[] | select(terms_match($b.pv | pv_terms; .))] | length) == 0)] as $stuck
      | [$others[] | select(. as $n | $p | fits_constraints($n))
         | select(. as $n | $bound | all(terms_match(.pv | pv_terms; $n))) | .metadata.name] as $cands
      | {pod: $p, ref: ($p | pod_ref), nsname: ($p | ns_name), managed: (($p | controller_ref) != null),
         pdbs: ($p | pdbs_for($allpdbs)), wl: $wl, req: ($p | pod_requests), emptydirs: ($p | emptydirs),
         ready: ($p | pod_is_ready), running: ($p.status.phase == "Running"), stuck: $stuck, candidates: $cands,
         grace: ($p.spec.terminationGracePeriodSeconds // 30)}
    ] as $ev
  # Approximate placement of the recreated pods on the other nodes (largest first).
  | ($others_inspected | map(. as $n | ($nodemap[$n] | node_alloc) as $a | ($usage[$n] // {cpu: 0, mem: 0, pods: 0}) as $u
      | {key: $n, value: {cpu: ($a.cpu - $u.cpu), mem: ($a.mem - $u.mem), pods: ($a.pods - $u.pods)}}) | from_entries) as $free
  | [$ev[] | select(.managed and (.stuck | length) == 0 and (.candidates | length) > 0)] as $movable
  | (reduce ($movable | sort_by((0 - .req.cpu), (0 - .req.mem), .ref))[] as $e ({free: $free, unplaced: []};
      . as $st
      | ([$e.candidates[] | select(. as $n | ($st.free[$n] // null) != null
            and $st.free[$n].cpu >= $e.req.cpu and $st.free[$n].mem >= $e.req.mem and $st.free[$n].pods >= 1)]
         | sort_by(. as $n | 0 - $st.free[$n].cpu) | .[0]) as $pick
      | if $pick == null then .unplaced += [$e.ref]
        else .free[$pick].cpu -= $e.req.cpu | .free[$pick].mem -= $e.req.mem | .free[$pick].pods -= 1
        end)) as $placement
  | [$movable[] | select(. as $e | ($placement.unplaced | index($e.ref)) != null)] as $unplaced
  # Unplaced for sure only when every candidate node was inspected.
  | [$unplaced[] | select(all(.candidates[]; . as $n | ($inspected | index($n)) != null))] as $unplaced_sure
  # A pod can come back elsewhere if it is managed, has a candidate node and
  # was placed (or could only miss on nodes that were not inspected).
  | ([$movable[] | select(. as $e | ($unplaced_sure | map(.ref) | index($e.ref)) == null) | .ref]) as $replaceable
  | ($ev | map(select(.managed)) | map(.req) | {cpu: (map(.cpu) | add // 0), mem: (map(.mem) | add // 0)}) as $moving_req
  | [
      # ---- per pod: PodDisruptionBudgets
      ($ev[] | . as $e
        | if ($e.pdbs | length) > 1 then
            {id: "drain.multiple_pdbs", severity: "high", object: $e.ref,
             title: "Pod is selected by \($e.pdbs | length) PodDisruptionBudgets, so the eviction API refuses to evict it",
             evidence: ([$e.pdbs[] | "\(pdb_desc); selector: \(.spec.selector | selector_desc)"]
                        + ["The eviction API answers \"This pod has more than one PodDisruptionBudget, which the eviction subresource does not support.\" and kubectl drain fails for this pod."]),
             next_steps: ["Compare the selectors: kubectl get pdb -n \($e.pod.metadata.namespace) -o wide",
                          "Proposed (HUMAN-RUN): make the selectors disjoint in source control, or delete the redundant budget: kubectl delete pdb \($e.pdbs[1].metadata.name) -n \($e.pod.metadata.namespace). Blast radius: pods selected only by that budget lose disruption protection. Rollback: re-apply the PodDisruptionBudget manifest."],
             route_to: null}
          elif ($e.pdbs | length) == 1 and $e.running then
            $e.pdbs[0] as $b
            | ($b.status.disruptionsAllowed // 0) as $allowed
            | ($b.status.currentHealthy // 0) as $cur
            | ($b.status.desiredHealthy // 0) as $des
            | ($b.status.expectedPods // 0) as $exp
            | ($b.spec.unhealthyPodEvictionPolicy // "IfHealthyBudget") as $policy
            | (if $e.wl != null then "Workload: \($e.wl.kind) \($e.wl.name) with \($e.wl.replicas // "unknown") replica(s)" else "Workload: none (no controller)" end) as $wlline
            | "kubectl get pdb \($b.metadata.name) -n \($e.pod.metadata.namespace) -o yaml" as $show
            | if ($e.ready | not) then
                if $policy == "AlwaysAllow" then
                  {id: "drain.unhealthy_pod_policy", severity: "info", object: $e.ref,
                   title: "Pod is not Ready; PodDisruptionBudget \($b.metadata.name) allows evicting it anyway (unhealthyPodEvictionPolicy: AlwaysAllow)",
                   evidence: [($b | pdb_desc), "Pod Ready: false"], next_steps: [], route_to: null}
                elif $cur >= $des and $des > 0 then
                  {id: "drain.unhealthy_pod_policy", severity: "info", object: $e.ref,
                   title: "Pod is not Ready; it can be evicted because PodDisruptionBudget \($b.metadata.name) is still satisfied",
                   evidence: [($b | pdb_desc), "Pod Ready: false"], next_steps: [], route_to: null}
                elif $allowed <= 0 then
                  {id: "drain.pdb_blocks", severity: "high", object: $e.ref,
                   title: "Eviction of this not-Ready pod is blocked by PodDisruptionBudget \($b.metadata.name), which is already violated",
                   evidence: [($b | pdb_desc), "Pod Ready: false", $wlline,
                              "With unhealthyPodEvictionPolicy IfHealthyBudget (the default) a not-Ready pod can be evicted only while currentHealthy >= desiredHealthy (\($cur) < \($des) here)."],
                   next_steps: [$show,
                                "Fix the pods that are not Ready first (run k8s-crashloop-triage on namespace \($e.pod.metadata.namespace)); the drain retries this eviction until they recover.",
                                "Proposed (HUMAN-RUN): set unhealthyPodEvictionPolicy: AlwaysAllow on the budget in source control so broken pods never block node maintenance. Blast radius: not-Ready pods of this workload can be evicted at any time. Rollback: remove the field again."],
                   route_to: "k8s-crashloop-triage"}
                else empty
                end
              elif $allowed <= 0 then
                {id: "drain.pdb_blocks", severity: "high", object: $e.ref,
                 title: "Eviction is blocked by PodDisruptionBudget \($b.metadata.name) (0 disruptions allowed); the drain would retry it forever",
                 evidence: [($b | pdb_desc), "Selector: \($b.spec.selector | selector_desc)", $wlline, "Pod Ready: true"],
                 next_steps: ([$show]
                   + (if $exp > 0 and $exp <= $des then
                        ["This budget can never allow a disruption: it requires \($des) healthy pod(s) and only \($exp) exist."]
                        + (if $e.wl != null and ($e.wl.kind == "Deployment" or $e.wl.kind == "StatefulSet") and ($e.wl.replicas // null) != null then
                             ["Proposed (HUMAN-RUN): kubectl scale \($e.wl | wl_ref) -n \($e.pod.metadata.namespace) --replicas=\($e.wl.replicas + 1) and wait until the new pod is Ready on another node, then drain. Blast radius: one more pod of \($e.wl.name) runs and uses its requests. Rollback: kubectl scale \($e.wl | wl_ref) -n \($e.pod.metadata.namespace) --replicas=\($e.wl.replicas)"]
                           else ["Raise the replica count or relax the budget in source control before draining, or schedule downtime."] end)
                      elif $cur < $des then
                        ["The budget is already violated (\($cur) healthy, \($des) required): fix the pods that are not Ready first (k8s-crashloop-triage)."]
                      else
                        ["Every allowed disruption is in use right now (a rollout or another eviction is in progress): wait until all pods of the workload are Ready, then retry."]
                      end)),
                 route_to: null}
              else empty
              end
          else empty
          end),
      # ---- per pod: drain flags, data and availability risks
      ($ev[] | . as $e
        | (if ($e.managed | not) then
             {id: "drain.unmanaged_pod", severity: "medium", object: $e.ref,
              title: "Pod has no controller: drain refuses it without --force, and with --force it is deleted for good",
              evidence: ["ownerReferences: no controller", "Phase: \($e.pod.status.phase // "unknown")"],
              next_steps: ["Save its manifest before anything else (read-only): kubectl get pod \($e.pod.metadata.name) -n \($e.pod.metadata.namespace) -o yaml",
                           "Prefer running it under a Deployment or StatefulSet before the drain; nothing recreates a bare pod after it is deleted."],
              route_to: null}
           else empty end),
          (if ($e.emptydirs | length) > 0 then
             {id: "drain.emptydir_data", severity: "low", object: $e.ref,
              title: "Pod has emptyDir data that is deleted with it (needs --delete-emptydir-data)",
              evidence: ["emptyDir volumes: \($e.emptydirs | join(", "))"],
              next_steps: ["Confirm the emptyDir volumes hold only cache or scratch data; anything else is lost when the pod is evicted."],
              route_to: null}
           else empty end),
          ($e.stuck[] as $s
           | {id: "drain.local_pv", severity: "medium", object: $e.ref,
              title: "Pod uses a PersistentVolume that only this node can mount; its replacement stays Pending until the node is back",
              evidence: ["PersistentVolume \($s.pv.metadata.name) (\($s.pv | pv_kind)) for claim \($s.claim)",
                         "Node affinity: \([($s.pv | pv_terms)[] | [(.matchExpressions // [])[], (.matchFields // [])[] | req_str] | join(", ")] | join(" OR "))"],
              next_steps: ["Plan downtime for this replica, or move the data to storage that other nodes can mount; uncordoning the node brings the pod back.",
                           "Check the claim: kubectl get pvc \($s.claim) -n \($e.pod.metadata.namespace) -o wide"],
              route_to: null}),
          (if $e.managed and ($e.stuck | length) == 0 and ($e.candidates | length) == 0 and ($others | length) > 0 then
             {id: "drain.no_eligible_node", severity: "medium", object: $e.ref,
              title: "No other schedulable node matches this pod's placement rules; its replacement will stay Pending",
              evidence: (($e.pod | pinning_desc)
                + ["Pod tolerations (besides the default not-ready/unreachable ones): \([($e.pod.spec.tolerations // [])[] | select(is_default_toleration | not) | toleration_str] | if length == 0 then "none" else join("; ") end)"]
                + ["Other schedulable nodes: \([$others[0:10][] | "\(.metadata.name)\(if (hard_taints | length) > 0 then " (taints: \(hard_taints | map(taint_str) | join(", ")))" else "" end)"] | join(", "))\(if ($others | length) > 10 then " and \(($others | length) - 10) more" else "" end)"]),
              next_steps: ["Relax the pinning (for example a kubernetes.io/hostname selector) in source control, or plan downtime for this pod."],
              route_to: null}
           else empty end),
          (if $e.wl != null and ($e.wl.replicas // 0) == 1 and ($e.wl.kind == "Deployment" or $e.wl.kind == "StatefulSet" or $e.wl.kind == "ReplicaSet")
              and ([$e.pdbs[] | select(($e.running and (.status.disruptionsAllowed // 0) <= 0))] | length) == 0 then
             {id: "drain.single_replica", severity: "medium", object: $e.ref,
              title: "Only replica of \($e.wl.kind) \($e.wl.name): the drain causes an outage until its replacement is Ready elsewhere",
              evidence: ["\($e.wl.kind) \($e.wl.name): replicas=1",
                         (if ($e.pdbs | length) == 0 then "No PodDisruptionBudget selects it, so the eviction is not delayed" else "PodDisruptionBudget \($e.pdbs[0].metadata.name) allows the eviction" end)],
              next_steps: (if $e.wl.kind == "Deployment" then
                             ["Proposed (HUMAN-RUN): kubectl scale deployment/\($e.wl.name) -n \($e.pod.metadata.namespace) --replicas=2 before the drain (and add a PodDisruptionBudget). Blast radius: one more pod runs and uses its requests. Rollback: kubectl scale deployment/\($e.wl.name) -n \($e.pod.metadata.namespace) --replicas=1"]
                           else ["A single StatefulSet or ReplicaSet member is unavailable while it moves; schedule the drain in a maintenance window."] end),
              route_to: null}
           else empty end),
          (if $e.grace > long_grace_seconds then
             {id: "drain.long_grace_period", severity: "low", object: $e.ref,
              title: "Pod may take up to \($e.grace | human_duration) to terminate (terminationGracePeriodSeconds=\($e.grace))",
              evidence: ["terminationGracePeriodSeconds: \($e.grace)"],
              next_steps: ["The drain waits for the pod to exit; allow for it in the maintenance window. Shorten it with --grace-period only if a faster shutdown is safe for this application."],
              route_to: null}
           else empty end)),
      # ---- per budget: evictions beyond disruptionsAllowed wait for replacements
      ([$ev[] | select(.running and .ready and (.pdbs | length) == 1)] | group_by(.pdbs[0] | ns_name) | .[]
        | . as $members
        | $members[0].pdbs[0] as $b
        | ($b.status.disruptionsAllowed // 0) as $allowed
        | select($allowed > 0 and ($members | length) > $allowed)
        | [$members[] | select(. as $m | ($replaceable | index($m.ref)) == null)] as $stranded
        | if ($stranded | length) > 0 then
            {id: "drain.pdb_stall", severity: "high", object: "pdb/\($b | ns_name)",
             title: "Drain of \($tn) would stall on PodDisruptionBudget \($b.metadata.name): it allows \($allowed) disruption(s), the node runs \($members | length) of its pods, and their replacements cannot start elsewhere",
             evidence: [($b | pdb_desc), "Pods on \($tn): \($members | map(.nsname) | join(", "))",
                        "Replacements that cannot be scheduled on another node: \($stranded | map(.nsname) | join(", "))"],
             next_steps: ["The drain evicts \($allowed) pod(s), then retries the rest until a replacement is Ready, which cannot happen; fix the placement or capacity findings for these pods first (no_eligible_node, local_pv, insufficient_capacity)."],
             route_to: null}
          else
            {id: "drain.pdb_wait", severity: "info", object: "pdb/\($b | ns_name)",
             title: "PodDisruptionBudget \($b.metadata.name) lets the drain of \($tn) evict \($allowed) of its \($members | length) pods at a time",
             evidence: [($b | pdb_desc), "Pods on \($tn): \($members | map(.nsname) | join(", "))"],
             next_steps: ["The drain evicts the rest as soon as the replacements are Ready on other nodes; expect it to take a few minutes."],
             route_to: null}
          end),
      # ---- per node: capacity on the other nodes
      (if ([$ev[] | select(.managed)] | length) > 0 and ($others | length) == 0 then
         {id: "drain.insufficient_capacity", severity: "medium", object: "node/\($tn)",
          title: "No other Ready, schedulable node exists, so no evicted pod can be rescheduled",
          evidence: ["Nodes: \($allnodes | map("\(.metadata.name) (\(if node_ready then "Ready" else "NotReady" end)\(if (.spec.unschedulable // false) then ", cordoned" else "" end))") | join(", "))"],
          next_steps: ["Add a node (or uncordon one) before draining \($tn)."], route_to: null}
       elif ($unplaced_sure | length) > 0 then
         {id: "drain.insufficient_capacity", severity: "medium", object: "node/\($tn)",
          title: "Other schedulable nodes lack room for \($unplaced_sure | length) evicted pod(s); they would stay Pending",
          evidence: (["Recreated pods request \(cpu_mem($moving_req)) in total",
                      "Free on other inspected nodes (allocatable minus requests): \([$others_inspected[] as $n | "\($n) \(cpu_mem($free[$n])), \($free[$n].pods) pod slot(s)\(if ($nodemap[$n] | hard_taints | length) > 0 then " [tainted: \($nodemap[$n] | hard_taints | map(taint_str) | join(", "))]" else "" end)"] | join("; "))"]
                     + [$unplaced_sure[] | "Does not fit: \(.nsname) requests \(cpu_mem(.req))"]),
          next_steps: ["Add capacity first (scale the node group or add a node) or lower over-sized requests; the scheduler places pods by requests, not by actual usage.",
                       "Compare requests with usage: kubectl top pods -A --sort-by=cpu"],
          route_to: null}
       else empty end)
    ] as $found
  | ($found | map(select(.severity == "high")) | length) as $nhigh
  | ($found | map(select(.severity == "medium" or .severity == "low")) | length) as $nrisk
  | (if $nhigh > 0 then "BLOCKED" elif $nrisk > 0 then "RISKY" else "READY" end) as $verdict
  | ([(if ($ds | length) > 0 then "--ignore-daemonsets" else empty end),
      (if ([$ev[] | select((.emptydirs | length) > 0)] | length) > 0 then "--delete-emptydir-data" else empty end),
      (if ([$ev[] | select(.managed | not)] | length) > 0 then "--force" else empty end)] | join(" ")) as $flags
  | "kubectl drain \($tn)\(if $flags != "" then " " + $flags else "" end)" as $draincmd
  | ([$ev[] | select(.managed | not) | .nsname]) as $unmanaged
  | ([$ev[] | select((.emptydirs | length) > 0) | .nsname]) as $edpods
  | ([$found[] | select(.id == "drain.single_replica") | .object]) as $singles
  | ($found | map(select(.severity != "info")) | group_by(.id) | map("\(.[0].id) x\(length)") | join(", ")) as $summary
  | $found + [
      {id: "drain.verdict",
       severity: ({"BLOCKED": "high", "RISKY": "medium", "READY": "info"}[$verdict]),
       object: "node/\($tn)",
       title: (if $verdict == "BLOCKED" then "BLOCKED: draining \($tn) would not complete"
               elif $verdict == "RISKY" then "RISKY: draining \($tn) completes but disrupts workloads or deletes data"
               else "READY: \($tn) can be drained; no blockers or outage risks found" end),
       evidence: ([
         "Node: \(if ($node | node_ready) then "Ready" else "NotReady (evicted pods stay Terminating until the kubelet confirms)" end)\(if ($node.spec.unschedulable // false) then ", already cordoned" else "" end)",
         "Pods on the node: \($here | length) (\($ev | length) to evict, \($ds | length) DaemonSet pod(s) left in place with --ignore-daemonsets, \($mirror | length) static pod(s) skipped, \($terminating | length) already terminating, \(($here | length) - ($active | length) - ($terminating | length)) finished)",
         (if $summary != "" then "Findings: \($summary)" else empty end),
         (if ([$ev[] | select(.managed)] | length) > 0 then "Recreated pods request \(cpu_mem($moving_req))" else "No evicted pod needs to be rescheduled" end)
           + "; other Ready, uncordoned nodes: \($others | length)"
           + (if ([$others[] | select((hard_taints | length) > 0)] | length) > 0 then " (\([$others[] | select((hard_taints | length) > 0)] | length) with NoSchedule/NoExecute taints)" else "" end)
           + (if ($others | length) > ($others_inspected | length) then ", \($others_inspected | length) inspected for capacity" else "" end)
       ]),
       next_steps: ([
         (if $verdict == "BLOCKED" then "Resolve the high-severity findings for this node first; as things stand the drain hangs or fails." else empty end),
         "Proposed (HUMAN-RUN)\(if $verdict == "BLOCKED" then ", only after the blockers are resolved" else "" end): kubectl cordon \($tn) && \($draincmd). Blast radius: \(if ($ev | length) > 0 then "evicts \($ev | length) pod(s) (\($ev | map(.nsname) | .[0:8] | join(", "))\(if ($ev | length) > 8 then ", ..." else "" end))" else "evicts no pods" end)\(if ($unmanaged | length) > 0 then "; deletes \($unmanaged | length) unmanaged pod(s) for good (\($unmanaged | join(", ")))" else "" end)\(if ($edpods | length) > 0 then "; discards the emptyDir data of \($edpods | join(", "))" else "" end)\(if ($singles | length) > 0 then "; takes \($singles | length) single-replica workload(s) offline until rescheduled" else "" end); no new pods are scheduled on \($tn) until it is uncordoned. Rollback: kubectl uncordon \($tn) (evicted pods do not move back by themselves\(if ($unmanaged | length) > 0 then "; pods deleted with --force are gone" else "" end)\(if ($edpods | length) > 0 then "; emptyDir data cannot be restored" else "" end)).",
         "To test the evictions against the budgets without evicting anything, a human can run the server-side dry run: \($draincmd) --dry-run=server --timeout=60s"
       ]),
       route_to: null}
    ];

# ---------------------------------------------------------------- main ----

($nodes[0] | items) as $allnodes
| ($allnodes | map({key: .metadata.name, value: .}) | from_entries) as $nodemap
| ($node_pods[0] | items) as $npods
| ($pdbs[0] | items) as $allpdbs
| {deploy: ($deployments[0] | items | map({key: ns_name, value: .}) | from_entries),
   sts: ($statefulsets[0] | items | map({key: ns_name, value: .}) | from_entries),
   rs: ($replicasets[0] | items | map({key: ns_name, value: .}) | from_entries)} as $maps
| ($pvcs[0] | items | map({key: ns_name, value: .}) | from_entries) as $pvcmap
| ($pvs[0] | items | map({key: .metadata.name, value: .}) | from_entries) as $pvmap
| ($drain_scope[0] // {}) as $sc
| ($sc.targets // ($allnodes | map(.metadata.name) | sort)) as $targets
| ($sc.inspected // ($allnodes | map(.metadata.name))) as $inspected
| usage_by_node($npods) as $usage
| [$targets[] as $tn | ($nodemap[$tn] // null) | select(. != null) as $node
   | analyze_node($node; $allnodes; $nodemap; $npods; $allpdbs; $maps; $pvcmap; $pvmap; $usage; $inspected) | .[]] as $all
| [$all[] | {id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: null}] as $findings
| [$findings[] | select(.id == "drain.verdict") | .title | split(":") | .[0]] as $verdicts
| {
    title: "Drain readiness",
    findings: $findings,
    notes: ([
      "Checked \($verdicts | length) node(s): \($verdicts | map(select(. == "BLOCKED")) | length) BLOCKED, \($verdicts | map(select(. == "RISKY")) | length) RISKY, \($verdicts | map(select(. == "READY")) | length) READY. Each node is evaluated as if it were the only one drained.",
      "The capacity check is approximate: it uses pod requests, nodeSelector, required node affinity, taints and PersistentVolume node affinity, and ignores pod (anti-)affinity and topology spread."
    ]
    + (if ($sc.truncated // false) then ["Only the first \($targets | length) of \($sc.total) nodes were checked; pass --node for the others."] else [] end)
    + [$targets[] | select(. as $t | ($inspected | index($t)) == null) | "Pods on \(.) were not captured, so its verdict is incomplete."])
  }
