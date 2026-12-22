# connectivity.jq - explain why traffic cannot reach a Kubernetes Service.
# Inputs (from service-connectivity.sh via ro_report): $service, $endpointslices,
# $pods, $netpols, $source_netpols, $namespaces, $dns_deployments,
# $dns_endpointslices, $nodes, $query, $now. Output: {title, findings, notes}.
include "_k8s";

# ------------------------------------------------------------- helpers ----

def probe_text:
  if . == null then "none"
  elif .httpGet then "httpGet \(.httpGet.path // "/") port \(.httpGet.port)"
  elif .tcpSocket then "tcpSocket port \(.tcpSocket.port)"
  elif .exec then "exec \((.exec.command // []) | join(" "))"
  elif .grpc then "grpc port \(.grpc.port)"
  else "unknown"
  end;

def labels_text: to_entries | map("\(.key)=\(.value)") | join(",");

def pod_ready: any((.status.conditions // [])[]; .type == "Ready" and .status == "True");

# Named ports of a pod's containers and native sidecars: {"name/PROTO": number}.
# The first match wins, as in the EndpointSlice controller.
def named_ports:
  [(.spec.containers // [])[], ((.spec.initContainers // [])[] | select(.restartPolicy == "Always"))
   | (.ports // [])[] | select((.name // "") != "")
   | {key: "\(.name)/\(.protocol // "TCP")", value: .containerPort}]
  | reverse | from_entries;

def declared_ports:
  [(.spec.containers // [])[], ((.spec.initContainers // [])[] | select(.restartPolicy == "Always"))
   | (.ports // [])[] | {name: (.name // null), port: .containerPort, protocol: (.protocol // "TCP")}];

def port_decl_text: (if .name then "\(.name) " else "" end) + "\(.port)/\(.protocol)";

# The pod port a Service port sends traffic to (null when a named targetPort
# does not exist on the pod), as the EndpointSlice controller resolves it.
def resolve_target($sp):
  ($sp.targetPort // $sp.port) as $tp
  | if ($tp | type) == "number" then $tp
    else named_ports["\($tp)/\($sp.protocol // "TCP")"] // null
    end;

def sp_text:
  "\(.name // "unnamed") \(.port)/\(.protocol // "TCP") -> targetPort \(.targetPort // .port)"
  + (if .nodePort then ", nodePort \(.nodePort)" else "" end);

def ep_ready: .conditions.ready as $r | ($r == null or $r == true);
def ep_serving: .conditions.serving as $r | ($r == null or $r == true);
def ep_terminating: .conditions.terminating == true;
def ep_text:
  "\((.addresses // [])[0] // "?")"
  + (if .targetRef.name then " (pod \(.targetRef.name))" else "" end)
  + " ready=\(ep_ready) serving=\(ep_serving) terminating=\(ep_terminating)";

def slice_has_port($sp):
  any((.ports // [])[]; (.name // "") == ($sp.name // "") and (.protocol // "TCP") == ($sp.protocol // "TCP"));

def unready_text:
  . as $p
  | if .metadata.deletionTimestamp != null then "terminating"
    elif (.status.phase // "") == "Pending"
      and any((.status.conditions // [])[]; .type == "PodScheduled" and .status == "False")
    then "not scheduled (Pending)"
    else
      ([container_views | select(.init | not) | select(.status.ready != true)
        | "container \(.name) "
          + (if .status.state.waiting then "waiting (\(.status.state.waiting.reason // "unknown"))"
             elif .status.state.terminated then "terminated (\(.status.state.terminated.reason // "unknown"))"
             elif .spec.readinessProbe then "running but failing its readiness probe (\(.spec.readinessProbe | probe_text))"
             else "running but not ready"
             end)]
       + [(.spec.readinessGates // [])[] | .conditionType as $ct
          | select(any(($p.status.conditions // [])[]; .type == $ct and .status == "True") | not)
          | "readiness gate \($ct) is not True"]) as $why
      | if ($why | length) > 0 then $why | join("; ")
        else ([(.status.conditions // [])[] | select(.type == "Ready") | "Ready=\(.status) \(.reason // "")"] | first) // "not ready"
        end
    end;

# Optimal string alignment distance (edits plus adjacent transpositions).
def osa($a; $b):
  ($a | explode) as $s | ($b | explode) as $t
  | ($s | length) as $n | ($t | length) as $m
  | if $n == 0 then $m
    elif $m == 0 then $n
    else
      reduce range(1; $n + 1) as $i ({pp: [], p: [range(0; $m + 1)]};
        .p as $prev | .pp as $pp
        | (reduce range(1; $m + 1) as $j ([$i];
            (if $s[$i - 1] == $t[$j - 1] then 0 else 1 end) as $cost
            | ([$prev[$j] + 1, .[$j - 1] + 1, $prev[$j - 1] + $cost] | min) as $v
            | . + [if $i > 1 and $j > 1 and $s[$i - 1] == $t[$j - 2] and $s[$i - 2] == $t[$j - 1]
                   then ([$v, $pp[$j - 2] + 1] | min) else $v end])) as $row
        | {pp: $prev, p: $row})
      | .p[$m]
    end;

# Per selector term: evidence lines and a suggested replacement value, if any.
def near_misses($sel; $pods):
  [$sel | to_entries[] | . as $e
   | [$pods[] | select((.metadata.labels // {})[$e.key] == $e.value)] as $exact
   | if ($exact | length) > 0 then
       {line: "\($e.key)=\($e.value) alone matches \($exact | length) pod(s)", fix: null}
     else
       ([$pods[] | (.metadata.labels // {})[$e.key] // empty] | unique) as $vals
       | (if ($e.value | length) <= 4 then 1 else 2 end) as $maxd
       | ([$vals[] | {v: ., d: osa($e.value; .)} | select(.d <= $maxd)] | sort_by(.d) | first) as $close
       | ([$pods[] | (.metadata.labels // {}) | to_entries[] | select(.value == $e.value and .key != $e.key) | .key] | unique) as $keys
       | if $close != null then
           [$pods[] | select((.metadata.labels // {})[$e.key] == $close.v) | .metadata.name] as $names
           | {line: "No pod has \($e.key)=\($e.value); \($names | length) pod(s) have \($e.key)=\($close.v): \($names[0:3] | join(", "))",
              fix: {key: $e.key, value: $close.v}}
         elif ($keys | length) > 0 then
           {line: "No pod has \($e.key)=\($e.value), but pods have \($keys | map("\(.)=\($e.value)") | join(", ")) (wrong label key?)", fix: null}
         elif ($vals | length) > 0 then
           {line: "No pod has \($e.key)=\($e.value); values of \($e.key) in use: \($vals[0:5] | join(", "))", fix: null}
         else
           {line: "No pod in the namespace has a label \($e.key)", fix: null}
         end
     end];

# ------------------------------------------------- NetworkPolicy logic ----
# Answers are 2 (yes), 1 (maybe: needs IP addresses or unknown labels) or 0 (no).

def t_and($a; $b): if $a < $b then $a else $b end;
def t_or($a; $b): if $a > $b then $a else $b end;
def t_any(f): reduce f as $x (0; t_or(.; $x));

def empty_selector: ((.matchLabels // {}) | length) == 0 and ((.matchExpressions // []) | length) == 0;

# A LabelSelector against labels that may be unknown (null).
def sel_t($labels):
  if $labels == null then (if empty_selector then 2 else 1 end)
  elif selector_matches($labels) then 2
  else 0
  end;

def sel_text:
  [((.matchLabels // {}) | to_entries[] | "\(.key)=\(.value)"),
   ((.matchExpressions // [])[]
    | if .operator == "In" then "\(.key) in (\((.values // []) | join(",")))"
      elif .operator == "NotIn" then "\(.key) notin (\((.values // []) | join(",")))"
      elif .operator == "Exists" then .key
      elif .operator == "DoesNotExist" then "!\(.key)"
      else "\(.key) \(.operator)"
      end)]
  | join(",");

# policyTypes as the API server defaults them: Ingress always, Egress only
# when the policy has egress rules.
def policy_types:
  if ((.spec.policyTypes // []) | length) > 0 then .spec.policyTypes
  else ["Ingress"] + (if ((.spec.egress // []) | length) > 0 then ["Egress"] else [] end)
  end;

def dir_rules($dir): if $dir == "Ingress" then (.spec.ingress // []) else (.spec.egress // []) end;
def rule_peers($dir): if $dir == "Ingress" then (.from // []) else (.to // []) end;

def peer_text($pol_ns):
  if .ipBlock != null then
    "ipBlock \(.ipBlock.cidr)" + (if ((.ipBlock.except // []) | length) > 0 then " except \(.ipBlock.except | join(","))" else "" end)
  elif .namespaceSelector != null then
    (if .podSelector == null or (.podSelector | empty_selector) then "any pod" else "pods with \(.podSelector | sel_text)" end)
    + (if (.namespaceSelector | empty_selector) then " in any namespace" else " in namespaces with \(.namespaceSelector | sel_text)" end)
  elif .podSelector != null then
    (if (.podSelector | empty_selector) then "any pod" else "pods with \(.podSelector | sel_text)" end) + " in namespace \($pol_ns)"
  else "an empty peer"
  end;

# One from/to peer against the other end of the connection.
# $party: {namespace, ns_labels, pod_labels, what}; labels are null when unknown.
# podSelector alone means pods in the policy's namespace; namespaceSelector
# alone means all pods in matching namespaces; both in one peer means AND.
def peer_t($party; $pol_ns):
  if .ipBlock != null then 1
  elif .namespaceSelector != null then
    t_and((.namespaceSelector | sel_t($party.ns_labels));
      (if .podSelector != null then (.podSelector | sel_t($party.pod_labels)) else 2 end))
  elif .podSelector != null then
    (if $party.namespace == $pol_ns then (.podSelector | sel_t($party.pod_labels)) else 0 end)
  else 0
  end;

def peer_maybe_why($party):
  if .ipBlock != null then "ipBlock \(.ipBlock.cidr) needs IP addresses to evaluate"
  elif .podSelector != null and $party.pod_labels == null and ((.podSelector | empty_selector) | not)
  then "depends on the labels of the \($party.what)"
  else "the labels of namespace \($party.namespace) are unknown"
  end;

def port_text:
  if .port == null then "all \(.protocol // "TCP") ports"
  else "\(.port)" + (if .endPort != null then "-\(.endPort)" else "" end) + "/\(.protocol // "TCP")"
  end;

# One ports[] entry against the destination pod port $d = {port, protocol,
# named}; named maps "name/PROTO" to numbers, or is null when unknown.
# Protocol defaults to TCP; a named port must be that pod's port.
def port_entry_t($d):
  if (.protocol // "TCP") != $d.protocol then 0
  elif .port == null then 2
  elif (.port | type) == "number" then
    (if .endPort != null then (if $d.port >= .port and $d.port <= .endPort then 2 else 0 end)
     elif $d.port == .port then 2
     else 0
     end)
  elif $d.named == null then 1
  elif ($d.named["\(.port)/\($d.protocol)"] // null) == $d.port then 2
  else 0
  end;

# Empty or missing ports match every port.
def ports_t($d): if ((. // []) | length) == 0 then 2 else t_any(.[] | port_entry_t($d)) end;

# Evaluate one direction of one connection against $pols. $subject = {namespace,
# labels} is the pod the policies protect (the destination for Ingress, the
# source for Egress); $peer is the other end; $d is the destination pod port.
# A pod is isolated if any policy selects it with $dir in its policyTypes; it is
# then allowed only if some rule matches both a peer (empty = all) and a port.
def evaluate($pols; $subject; $peer; $d; $dir):
  [$pols[]
   | select(.metadata.namespace == $subject.namespace and (policy_types | index($dir)) != null)
   | .metadata.namespace as $pns
   | ((.spec.podSelector // {}) | sel_t($subject.labels)) as $applies
   | select($applies > 0)
   | {name: .metadata.name, applies: $applies,
      selector: ((.spec.podSelector // {}) | sel_text),
      all_pods: ((.spec.podSelector // {}) | empty_selector),
      rules: [dir_rules($dir) | to_entries[] | .key as $i | .value
        | rule_peers($dir) as $peers
        | (if ($peers | length) == 0 then 2 else t_any($peers[] | peer_t($peer; $pns)) end) as $ft
        | (.ports | ports_t($d)) as $pt
        | {n: ($i + 1), t: t_and($ft; $pt), from_t: $ft, ports_t: $pt,
           peers: (if ($peers | length) == 0 then [(if $dir == "Ingress" then "any source" else "any destination" end)] else [$peers[] | peer_text($pns)] end),
           ports: [(.ports // [])[] | port_text],
           why: ([$peers[] | select(peer_t($peer; $pns) == 1) | peer_maybe_why($peer)]
                 + (if $pt == 1 then ["a named port of the \($peer.what) is unknown"] else [] end))}]}]
  | . as $ap
  | t_any($ap[] | .applies) as $iso
  | t_any($ap[] | .applies as $a | .rules[] | t_and($a; .t)) as $allow
  | {isolated: $iso, verdict: t_or(2 - $iso; $allow), policies: $ap};

def policy_lines($dir):
  (if $dir == "Ingress" then "source" else "destination" end) as $other
  | .policies[] | . as $p
  | (if (.rules | length) == 0 then
       ["\(.name): no \($dir | ascii_downcase) rules, so it allows nothing"
        + (if .all_pods then " (default deny: selects every pod)" else "" end)]
     else
       [.rules[]
        | "\($p.name) rule \(.n): \(if $dir == "Ingress" then "from" else "to" end) \(.peers | join(" or ")); "
          + (if (.ports | length) == 0 then "any port" else "ports \(.ports | join(", "))" end) + " -> "
          + (if .t == 2 then "allows"
             elif .t == 1 then "may allow (\(.why | unique | join("; ")))"
             elif .from_t == 0 and .ports_t == 0 then "neither the \($other) nor the port matches"
             elif .from_t == 0 then "the \($other) does not match"
             else "the port does not match"
             end)]
     end)[]
  | . + (if $p.applies == 1 then " [applies only if the source pod matches \($p.selector)]" else "" end);

def verdict_word: if . == 2 then "allowed" elif . == 1 then "undetermined" else "denied" end;

# --------------------------------------------------------------- inputs ----

($service[0]) as $svc
| ($query[0] // {}) as $q
| $svc.metadata.namespace as $ns
| $svc.metadata.name as $name
| "service/\($ns)/\($name)" as $obj
| ($svc.spec.type // "ClusterIP") as $type
| ($svc.spec.clusterIP == "None") as $headless
| ($svc.spec.selector // {}) as $sel
| (($sel | length) > 0) as $has_sel
| ($svc.spec.publishNotReadyAddresses == true) as $pnra
| ($pods[0] | items | map(select((.metadata.namespace // $ns) == $ns))) as $nspods
| [$nspods[] | select(is_active_pod)] as $active
| [$active[] | (.metadata.labels // {}) as $l | select($sel | map_selector_matches($l))] as $backends
| [$nspods[] | select(is_active_pod | not) | (.metadata.labels // {}) as $l | select($sel | map_selector_matches($l))] as $finished
| [$backends[] | select(pod_ready)] as $ready
| [$backends[] | select(pod_ready | not)] as $unready
| ($endpointslices[0] != null) as $have_es
| ($endpointslices[0] | items) as $slices
| [$slices[] | (.endpoints // [])[]] as $all_eps
| ($svc.spec.ports // []) as $allports
| ($q.port // null) as $want
| [$allports | to_entries[] | .key as $idx | .value
   | select($want == null or (.name // "") == $want or (.port | tostring) == $want)
   | . as $sp
   | {idx: $idx, sp: $sp, target: ($sp.targetPort // $sp.port), protocol: ($sp.protocol // "TCP"),
      pods: [$backends[] | {name: .metadata.name, port: resolve_target($sp), named: named_ports, labels: (.metadata.labels // {})}],
      eps: [$slices[] | select(slice_has_port($sp)) | (.endpoints // [])[]]}] as $views
| ($namespaces[0]) as $nsraw
| (if $nsraw == null then {}
   else ($nsraw | items | map({key: .metadata.name, value: ((.metadata.labels // {}) + {"kubernetes.io/metadata.name": .metadata.name})}) | from_entries)
   end) as $nslabels
| ($q.from_namespace // (if $q.from_labels != null then $ns else null end)) as $src_ns
| (if $src_ns == null then null
   else {namespace: $src_ns, ns_labels: ($nslabels[$src_ns] // null), pod_labels: ($q.from_labels // null), what: "source pod"}
   end) as $src
| (if $src == null then null
   elif $src.pod_labels == null then "any pod (labels not given)"
   else "pods with \($src.pod_labels | labels_text)"
   end) as $who
| (($svc.spec.selector // {}) | labels_text) as $seltext
| "\($name).\($ns).svc.cluster.local" as $fqdn
| ($dns_deployments[0]) as $dd
| ($dd | items | first) as $coredns
| ($netpols[0]) as $tpols_raw
| ($tpols_raw | items) as $tpols
| (if $src == null then null
   elif $src.namespace == $ns then $tpols_raw
   else $source_netpols[0]
   end) as $spols_raw
| ($spols_raw | items) as $spols
# Can the client reach cluster DNS (UDP 53 on the CoreDNS pods)?
| (if $src == null or $spols_raw == null then null
   else evaluate($spols; {namespace: $src.namespace, labels: $src.pod_labels};
          {namespace: "kube-system", ns_labels: ($nslabels["kube-system"] // null),
           pod_labels: ($coredns.spec.template.metadata.labels // null), what: "CoreDNS pods"};
          {port: 53, protocol: "UDP", named: (if $coredns == null then null else ($coredns | {spec: .spec.template.spec} | named_ports) end)};
          "Egress")
   end) as $dns_eg

# ---------------------------------------------------------- findings ----

| [
    # A --port that the Service does not have.
    (if $want != null and ($views | length) == 0 then
       finding("svc.port_not_found"; "high"; $obj;
         "Service \($name) has no port \"\($want)\"";
         ["Requested port: \($want)", "Service ports: \(if ($allports | length) == 0 then "none" else ($allports | map(sp_text) | join("; ")) end)"];
         ["Clients must dial a Service port (left of the arrow), not the container port; fix the client's URL or the Service port.",
          "Re-run without --port, or with one of the ports above."]; null)
     else empty end),

    # ExternalName: DNS only, nothing to select or proxy.
    (if $type == "ExternalName" then
       ($svc.spec.externalName // "") as $en
       | if ($en | test("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$")) then
           finding("svc.external_name_ip"; "high"; $obj;
             "ExternalName is an IP address (\($en)), which cluster DNS cannot resolve";
             ["type: ExternalName, externalName: \($en)",
              "Cluster DNS answers \($fqdn) with a CNAME to \($en); DNS treats it as a host name made of digits, so it never resolves to that address"];
             ["Proposed (HUMAN-RUN): replace the ExternalName with a Service without a selector plus an EndpointSlice for \($en) (in source control). Blast radius: every client of \($name) switches to the new address at once. Rollback: re-apply the previous ExternalName Service."]; null)
         else
           finding("svc.external_name"; "info"; $obj;
             "ExternalName Service: DNS returns a CNAME to \($en), and nothing is proxied";
             (["type: ExternalName, externalName: \($en)",
               "HTTP clients send Host: \($name) (or \($fqdn)), and TLS clients expect a certificate for that name; \($en) may reject both"]
              + (if ($allports | length) > 0 then ["spec.ports and targetPort are ignored: clients connect to \($en) on the port they dial"] else [] end)
              + (if $has_sel then ["spec.selector (\($seltext)) is ignored for ExternalName Services"] else [] end)
              + ["Egress NetworkPolicies must allow the external addresses with ipBlock; pod and namespace selectors never match an external host"]);
             ["Check that \($en) resolves and answers from inside the cluster with the HUMAN-RUN probe pod in the notes.",
              "For HTTP or TLS, call \($en) by its own name, or configure the client's Host header and TLS server name."]; null)
         end

     # No selector: endpoints are managed by hand (or mirrored from Endpoints).
     elif ($has_sel | not) then
       (if ($all_eps | length) == 0 then
          finding("svc.no_selector_no_endpoints"; "critical"; $obj;
            "Service has no selector and no EndpointSlices, so nothing backs it";
            ["spec.selector: none",
             (if $have_es then "EndpointSlices labeled kubernetes.io/service-name=\($name): \($slices | length)" else "EndpointSlices: could not be read" end),
             "Effect: kube-proxy rejects connections to a Service with no endpoints (clients see connection refused)"];
            ["If the Service should select pods, add the selector (compare with the pod labels: kubectl get pods -n \($ns) --show-labels).",
             "If it fronts an external address on purpose, create an EndpointSlice labeled kubernetes.io/service-name=\($name) (HUMAN-RUN, in source control)."]; null)
        elif ([$all_eps[] | select(ep_ready)] | length) == 0 then
          finding("svc.no_ready_backends"; "critical"; $obj;
            "Service has no selector and none of its \($all_eps | length) manually managed endpoint(s) is ready";
            ([$all_eps[0:5][] | "Endpoint \(ep_text)"]
             + ["Effect: kube-proxy rejects connections to a Service with no ready endpoints (clients see connection refused)"]);
            ["Whoever manages these EndpointSlices (label endpointslice.kubernetes.io/managed-by) marks them not ready; check that controller or the backend."]; null)
        else empty end)

     # Selector matches nothing.
     elif ($backends | length) == 0 then
       near_misses($sel; $active) as $nm
       | ([$nm[] | .fix // empty]) as $fixes
       | ($sel + ([$fixes[] | {key: .key, value: .value}] | from_entries)) as $suggest
       | finding("svc.selector_no_match"; "critical"; $obj;
           "Service selector \($seltext) matches no pods, so the Service has no endpoints";
           (["Selector: \($seltext)",
             "Matching pods: 0 of \($active | length) active pod(s) in namespace \($ns)"]
            + [$nm[] | .line]
            + (if ($nm | length) > 1 and ([$nm[] | select(.line | test("alone matches"))] | length) == ($nm | length)
               then ["Each selector term matches some pods, but no pod has all of them"] else [] end)
            + (if ($finished | length) > 0 then ["\($finished | length) matching pod(s) have finished (Succeeded/Failed) and never get endpoints"] else [] end)
            + (if $have_es then ["EndpointSlices: \($slices | length) slice(s), \($all_eps | length) endpoint(s)"] else [] end)
            + (if $headless then ["Headless Service: its DNS name returns no addresses"]
               else ["Effect: kube-proxy rejects connections to a Service with no endpoints (clients see connection refused)"] end));
           ((if ($fixes | length) > 0 then ["Did you mean \($suggest | labels_text)? Compare: kubectl get pods -n \($ns) -l \($suggest | labels_text)"]
             else ["Compare the selector with the pod labels: kubectl get pods -n \($ns) --show-labels"] end)
            + ["Proposed (HUMAN-RUN): fix spec.selector of Service \($name) in source control"
               + (if ($fixes | length) > 0 then ", or: kubectl patch service \($name) -n \($ns) --type=merge -p '\({spec: {selector: $suggest}} | tojson)'" else "" end)
               + ". Blast radius: the Service starts sending traffic to every pod the new selector matches. Rollback: re-apply the previous selector."]); null)

     # Pods match: readiness.
     elif $pnra then empty
     elif ($ready | length) == 0 then
       ([$all_eps[] | select(ep_ready | not)]) as $nre
       | (if any($unready[]; unready_text | test("Pending")) then "k8s-pending-pod-scheduling" else "k8s-crashloop-triage" end) as $route
       | finding((if $headless then "svc.headless_no_ready_endpoints" else "svc.no_ready_backends" end); "critical"; $obj;
           (if $headless then "Headless Service \($name) has no Ready pods, so its DNS name returns no addresses"
            else "None of the \($backends | length) pod(s) behind Service \($name) is Ready, so it has no ready endpoints" end);
           (["Selector \($seltext) matches \($backends | length) pod(s); Ready: 0"]
            + [$unready[0:5][] | "Pod \(.metadata.name): \(unready_text)"]
            + (if $have_es then ["EndpointSlice endpoints: \($all_eps | length), ready=false: \($nre | length)"] + [$nre[0:3][] | "Endpoint \(ep_text)"] else [] end)
            + (if $headless then ["Effect: DNS for \($fqdn) returns no A/AAAA records until a pod is Ready (unless publishNotReadyAddresses is set)"]
               else ["Effect: kube-proxy rejects connections to a Service with no ready endpoints (clients see connection refused)"] end));
           ["Find out why the pods are not Ready: run the \($route) skill for -n \($ns) -l \($seltext).",
            "Read the readiness probe failures: kubectl describe pod \($unready[0].metadata.name) -n \($ns)"]; $route)
     elif ($unready | length) > 0 then
       finding("svc.backends_not_ready"; "medium"; $obj;
         "\($unready | length) of \($backends | length) pod(s) behind Service \($name) are not Ready and receive no traffic";
         (["Selector \($seltext) matches \($backends | length) pod(s); Ready: \($ready | length)"]
          + [$unready[0:5][] | "Pod \(.metadata.name): \(unready_text)"]
          + (if $have_es then ["EndpointSlice endpoints: \($all_eps | length), ready: \([$all_eps[] | select(ep_ready)] | length)"] else [] end));
         ["The ready pods still serve; capacity is reduced. Check the unready pods with: kubectl describe pod \($unready[0].metadata.name) -n \($ns)",
          "Run the k8s-crashloop-triage skill if they restart or fail their probes."]; "k8s-crashloop-triage")
     else empty end),

    # Per Service port: targetPort resolution.
    (if $type != "ExternalName" and $has_sel and ($backends | length) > 0 then
       $views[] | . as $v
       | [$v.pods[] | select(.port == null)] as $miss
       | ([$backends[] | declared_ports[]] | unique) as $decl
       | if ($v.target | type) == "string" and ($miss | length) > 0 then
           (($miss | length) == ($v.pods | length)) as $all
           | ([$decl[] | select(.name == $v.target and .protocol != $v.protocol)] | first) as $wrongproto
           | ([$decl[] | select(.name != null)] | unique_by(.name) | map(.name)) as $names
           | (if ($names | length) == 1 then $names[0] elif ($decl | length) > 0 then $decl[0].port else "<port>" end) as $sugg
           | ([$slices[] | select(slice_has_port($v.sp) | not) | select(((.endpoints // []) | length) > 0)]) as $portless
           | finding("svc.target_port_unresolved"; (if $all then "critical" else "high" end); $obj;
               "targetPort \"\($v.target)\" is not a port name on \(if $all then "any" else "every" end) backend pod, so Service port \($v.sp.port) has \(if $all then "no" else "fewer" end) endpoints";
               (["Service port: \($v.sp | sp_text)",
                 "Backend containers declare: \(if ($decl | length) == 0 then "no ports" else ($decl | map(port_decl_text) | join(", ")) end)",
                 "Pods without a container port named \($v.target)/\($v.protocol): \($miss | length) of \($v.pods | length) (\($miss[0:3] | map(.name) | join(", ")))"]
                + (if $wrongproto != null then ["Container port \($wrongproto.name) is \($wrongproto.protocol), but the Service port is \($v.protocol)"] else [] end)
                + (if $have_es then ["EndpointSlice endpoints listing port \($v.sp.name // "(unnamed)"): \($v.eps | length)"]
                     + [$portless[0:2][] | "EndpointSlice \(.metadata.name): \((.endpoints // []) | length) endpoint(s) and no port \($v.sp.name // "(unnamed)") (the controller could not resolve the targetPort)"]
                   else [] end)
                + ["Effect: kube-proxy rejects connections to a Service port with no endpoints (clients see connection refused)"]);
               ["Point targetPort at a port the containers declare (\($decl | map(port_decl_text) | join(", "))), or name a container port \"\($v.target)\".",
                "Proposed (HUMAN-RUN): kubectl patch service \($name) -n \($ns) --type=json -p '\([{op: "replace", path: "/spec/ports/\($v.idx)/targetPort", value: $sugg}] | tojson)' (or fix it in source control). Blast radius: traffic on Service port \($v.sp.port) goes to that pod port at once. Rollback: patch targetPort back to \"\($v.target)\"."]; null)
         elif ($v.target | type) == "number" and ($decl | length) > 0
           and ([$decl[] | select(.port == $v.target and .protocol == $v.protocol)] | length) == 0 then
           finding("svc.target_port_not_declared"; "medium"; $obj;
             "targetPort \($v.target) is not a port any backend container declares (they declare \($decl | map(port_decl_text) | join(", ")))";
             ["Service port: \($v.sp | sp_text)",
              "Backend containers declare: \($decl | map(port_decl_text) | join(", "))",
              "Declaring containerPort is optional, so the app may still listen on \($v.target); if it does not, connections are refused or reset"];
             ["Check which port the application listens on (its configuration or startup log).",
              "Proposed (HUMAN-RUN): kubectl patch service \($name) -n \($ns) --type=json -p '\([{op: "replace", path: "/spec/ports/\($v.idx)/targetPort", value: (([$decl[] | select(.protocol == $v.protocol)] | first // $decl[0]) | .name // .port)}] | tojson)' (or fix it in source control). Blast radius: traffic on Service port \($v.sp.port) moves to that pod port at once. Rollback: patch targetPort back to \($v.target)."]; null)
         else empty end
     else empty end),

    # EndpointSlices that disagree with Ready pods.
    (if $type != "ExternalName" and $has_sel and $have_es and ($ready | length) > 0 and ($pnra | not) then
       $views[] | . as $v
       | select(all($v.pods[]; .port != null))
       | ([$v.eps[] | select(ep_ready)] | length) as $re
       | select($re == 0)
       | finding("svc.endpoints_out_of_sync"; "medium"; $obj;
           "\($ready | length) pod(s) are Ready, but the EndpointSlices list no ready endpoint for port \($v.sp.name // $v.sp.port)";
           ["Ready matching pods: \($ready | map(.metadata.name) | join(", "))",
            "EndpointSlices: \($slices | length); endpoints listing port \($v.sp.name // "(unnamed)"): \($v.eps | length), ready: 0"];
           ["EndpointSlices can lag a few seconds after a change; re-run the script.",
            "If it persists, check the slices and the controller that manages them: kubectl get endpointslices -n \($ns) -l kubernetes.io/service-name=\($name) -o yaml"]; null)
     else empty end),

    # externalTrafficPolicy / internalTrafficPolicy: Local.
    (if $type != "ExternalName" and ($ready | length) > 0 then
       ([$all_eps[] | select(ep_ready) | .nodeName // empty] | unique) as $epnodes
       | (if ($epnodes | length) > 0 then $epnodes else ([$ready[] | .spec.nodeName // empty] | unique) end) as $withep
       | ($nodes[0]) as $nraw
       | (if $nraw == null then null else [$nraw | items[] | .metadata.name] end) as $allnodes
       | (if $allnodes == null then [] else [$allnodes[] | select(. as $n | ($withep | index($n)) == null)] end) as $without
       | select(($without | length) > 0)
       | ((if ($type == "NodePort" or $type == "LoadBalancer") and $svc.spec.externalTrafficPolicy == "Local" then
            finding("svc.external_traffic_local"; "medium"; $obj;
              "externalTrafficPolicy: Local, and only \($withep | length) of \($allnodes | length) node(s) run a ready endpoint; external traffic sent to the others is dropped";
              ["Nodes with a ready local endpoint: \($withep | join(", "))",
               "Nodes without one (external traffic dropped): \($without | join(", "))"]
               + (if $svc.spec.healthCheckNodePort then ["healthCheckNodePort: \($svc.spec.healthCheckNodePort) (load balancers use it to skip nodes without endpoints)"] else [] end);
              ["Check that the load balancer health-checks healthCheckNodePort; clients that call a NodePort directly must use the nodes listed above.",
               "Spread the replicas across nodes (more replicas or topologySpreadConstraints) so every node can serve.",
               "Proposed (HUMAN-RUN): kubectl patch service \($name) -n \($ns) -p '{\"spec\":{\"externalTrafficPolicy\":\"Cluster\"}}'. Blast radius: client source IPs are replaced by node IPs and traffic may take an extra hop. Rollback: patch it back to Local."]; null)
          else empty end),
         (if $svc.spec.internalTrafficPolicy == "Local" then
            finding("svc.internal_traffic_local"; "medium"; $obj;
              "internalTrafficPolicy: Local: pods on \($without | length) node(s) without a ready endpoint cannot reach the Service";
              ["Nodes with a ready local endpoint: \($withep | join(", "))",
               "Nodes without one (in-cluster traffic dropped): \($without | join(", "))"];
              ["Run the backends on every node that has clients (often as a DaemonSet), or use internalTrafficPolicy: Cluster.",
               "Proposed (HUMAN-RUN): kubectl patch service \($name) -n \($ns) -p '{\"spec\":{\"internalTrafficPolicy\":\"Cluster\"}}'. Blast radius: in-cluster clients may reach backends on other nodes. Rollback: patch it back to Local."]; null)
          else empty end))
     else empty end),

    # LoadBalancer without an address.
    (if $type == "LoadBalancer" and ((($svc.status.loadBalancer.ingress // []) | length) == 0) then
       finding("svc.load_balancer_pending"; "medium"; $obj;
         "LoadBalancer Service has no external address yet";
         ["type: LoadBalancer, status.loadBalancer.ingress: none"]
          + (if $svc.spec.loadBalancerClass then ["loadBalancerClass: \($svc.spec.loadBalancerClass)"] else [] end);
         ["Read the Service events for errors from the load-balancer controller: kubectl describe service \($name) -n \($ns)",
          "Clusters without a load-balancer controller (kind, bare metal) never assign one; use the NodePort or install a controller."]; null)
     else empty end),

    # NetworkPolicy: a specific client.
    (if $type != "ExternalName" and $has_sel and ($backends | length) > 0 and $tpols_raw != null and $src != null then
       $views[] | . as $v
       | [$v.pods[] | select(.port != null)
          | . as $b
          | {name: $b.name,
             d: {port: $b.port, protocol: $v.protocol, named: $b.named},
             ing: evaluate($tpols; {namespace: $ns, labels: $b.labels}; $src; {port: $b.port, protocol: $v.protocol, named: $b.named}; "Ingress")}] as $res
       | select(($res | length) > 0)
       | ($res | map(select(.ing.verdict == 0))) as $denied
       | ($res | map(select(.ing.verdict == 1))) as $maybe
       | "port \($res[0].d.port)/\($v.protocol)" as $where
       | (["Source: \($who) in namespace \($src.namespace)"
           + (if $src.ns_labels != null then " (namespace labels: \($src.ns_labels | labels_text))" else " (namespace labels unknown)" end),
           "Destination: \($res | length) backend pod(s) of Service \($name) on \($where) (Service port \($v.sp.port))"]) as $head
       | ({from: [({namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": $src.namespace}}}
                   + (if $src.pod_labels != null then {podSelector: {matchLabels: $src.pod_labels}} else {} end))],
            ports: [{port: $res[0].d.port, protocol: $v.protocol}]} | tojson) as $rule
       | (if ($denied | length) > 0 then
            ($denied[0].ing) as $r
            | finding("svc.netpol_denied"; "high"; $obj;
                "NetworkPolicy denies ingress from \($who) in \($src.namespace) to Service \($name) on \($where)"
                  + (if ($denied | length) < ($res | length) then " for \($denied | length) of \($res | length) backend pod(s), so requests fail intermittently" else "" end);
                ($head
                 + ["Backend pods are isolated for ingress by: \($r.policies | map(.name) | join(", "))"]
                 + ([$r | policy_lines("Ingress")] | .[0:8])
                 + ["Traffic from each pod's own node (kubelet probes) is always allowed, so pods can be Ready while clients time out"]);
                ["Confirm the policies and namespace labels: kubectl get networkpolicy -n \($ns) -o yaml; kubectl get namespace \($src.namespace) --show-labels",
                 "Proposed (HUMAN-RUN): add this ingress rule to a policy that selects the backends (\($seltext)), in source control: \($rule). Blast radius: every pod the new peer matches can connect to these pods on that port. Rollback: remove the rule.",
                 "Reproduce from a pod with the same labels with the HUMAN-RUN probe pod in the notes; a policy drop shows as TIMEOUT."]; null)
          elif ($maybe | length) > 0 then
            ($maybe[0].ing) as $r
            | finding("svc.netpol_undetermined"; "medium"; $obj;
                "NetworkPolicy may or may not allow ingress from \($who) in \($src.namespace) on \($where)";
                ($head
                 + ["Backend pods are isolated for ingress by: \($r.policies | map(.name) | join(", "))"]
                 + ([$r | policy_lines("Ingress")] | .[0:8]));
                ["ipBlock peers match IP addresses, and the client's pod IP (or the node IP after SNAT) decides; compare them with: kubectl get pods -n \($src.namespace) -o wide",
                 "Pass --from-labels with the client's exact labels if a rule depends on them.",
                 "Reproduce with the HUMAN-RUN probe pod in the notes."]; null)
          else
            ($res[0].ing) as $r
            | finding("svc.netpol_allowed"; "info"; $obj;
                (if $r.isolated == 0 then "No NetworkPolicy isolates the backends for ingress: \($who) in \($src.namespace) may connect on \($where)"
                 else "NetworkPolicy allows ingress from \($who) in \($src.namespace) on \($where)" end);
                ($head
                 + (if $r.isolated == 0 then [] else ["Backend pods are isolated for ingress by: \($r.policies | map(.name) | join(", "))"] + ([$r | policy_lines("Ingress")] | .[0:8]) end));
                ["Ingress policy is not the blocker; check the other findings, egress policies on the client and DNS."]; null)
          end)
     else empty end),

    # NetworkPolicy: egress from the client to the backends.
    (if $type != "ExternalName" and $has_sel and ($backends | length) > 0 and $src != null and $spols_raw != null then
       ({namespace: $src.namespace, labels: $src.pod_labels}) as $subj
       | $views[] | . as $v
       | [$v.pods[] | select(.port != null) | . as $b
          | {name: $b.name, port: $b.port,
             eg: evaluate($spols; $subj; {namespace: $ns, ns_labels: ($nslabels[$ns] // null), pod_labels: $b.labels, what: "backend pod"};
                          {port: $b.port, protocol: $v.protocol, named: $b.named}; "Egress")}] as $res
       | select(($res | length) > 0 and $res[0].eg.isolated > 0)
       | ($res | map(select(.eg.verdict == 0))) as $denied
       | ($res | map(select(.eg.verdict == 1))) as $maybe
       | "port \($res[0].port)/\($v.protocol)" as $where
       | (["Source: \($who) in namespace \($src.namespace)",
           "Destination: \($res | length) backend pod(s) of Service \($name) (\($seltext)) in namespace \($ns) on \($where)"]) as $head
       | if ($denied | length) > 0 then
           ($denied[0].eg) as $r
           | finding("svc.netpol_egress_denied"; "high"; $obj;
               "Egress NetworkPolicy in \($src.namespace) blocks \($who) from reaching Service \($name) on \($where)";
               ($head
                + ["Source pods are isolated for egress by: \($r.policies | map(.name) | join(", "))"]
                + ([$r | policy_lines("Egress")] | .[0:8]));
               ["Egress is evaluated on the backend pod and port (after the Service address is translated), so allow the backend pods, not the ClusterIP.",
                "Proposed (HUMAN-RUN): add an egress rule to a policy that selects the client, in source control: \({to: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": $ns}}, podSelector: {matchLabels: $sel}}], ports: [{port: $res[0].port, protocol: $v.protocol}]} | tojson). Blast radius: the selected client pods can open connections to those pods. Rollback: remove the rule."]; null)
         elif ($maybe | length) > 0 then
           ($maybe[0].eg) as $r
           | finding("svc.netpol_undetermined"; "medium"; $obj;
               "Egress NetworkPolicy in \($src.namespace) may or may not let \($who) reach Service \($name) on \($where)";
               ($head
                + ["Source pods may be isolated for egress by: \($r.policies | map(.name) | join(", "))"]
                + ([$r | policy_lines("Egress")] | .[0:8]));
               ["Pass --from-labels with the client's exact pod labels to resolve which egress policies apply.",
                "Reproduce with the HUMAN-RUN probe pod in the notes."]; null)
         else empty end
     else empty end),

    # NetworkPolicy: can the client reach cluster DNS at all?
    ($dns_eg
     | select(. != null and .isolated > 0 and .verdict == 0) as $r
     | ($coredns.spec.template.metadata.labels // null) as $dnslabels
     | finding("svc.netpol_egress_blocks_dns"; "high"; $obj;
         "Egress NetworkPolicy in \($src.namespace) blocks DNS (UDP 53 to CoreDNS), so the client cannot resolve \($fqdn)";
         (["Source: \($who) in namespace \($src.namespace)",
           "Source pods are isolated for egress by: \($r.policies | map(.name) | join(", "))"]
          + ([$r | policy_lines("Egress")] | .[0:8])
          + (if $dnslabels != null then ["CoreDNS pods: \($dnslabels | labels_text) in namespace kube-system"] else ["CoreDNS pod labels unknown (Deployment not readable)"] end)
          + ["Effect: lookups time out before any connection is attempted, which looks like a connectivity failure"]);
         ["Proposed (HUMAN-RUN): add this egress rule to a policy that selects the client, in source control: \({to: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": "kube-system"}}, podSelector: {matchLabels: ($dnslabels // {"k8s-app": "kube-dns"})}}], ports: [{port: 53, protocol: "UDP"}, {port: 53, protocol: "TCP"}]} | tojson). Blast radius: the selected pods can query cluster DNS. Rollback: remove the rule."]; null)),

    # NetworkPolicy without a client: who isolates the backends.
    (if $type != "ExternalName" and $has_sel and ($backends | length) > 0 and $tpols_raw != null and $src == null then
       ([$tpols[] | select((policy_types | index("Ingress")) != null and ((.spec.podSelector // {}) | empty_selector) and ((.spec.ingress // []) | length) == 0) | .metadata.name]) as $dd_names
       | $views[] | . as $v
       | [$v.pods[] | select(.port != null) | . as $b
          | {name: $b.name, port: $b.port,
             ing: evaluate($tpols; {namespace: $ns, labels: $b.labels}; {namespace: null, ns_labels: null, pod_labels: null, what: "source"};
                           {port: $b.port, protocol: $v.protocol, named: $b.named}; "Ingress")}] as $res
       | select(($res | length) > 0)
       | ($res | map(select(.ing.isolated > 0))) as $iso
       | select(($iso | length) > 0)
       | ($iso | map(select([.ing.policies[] | .rules[] | select(.ports_t > 0)] | length == 0))) as $closed
       | "port \($res[0].port)/\($v.protocol)" as $where
       | (if ($closed | length) > 0 then
            ($closed[0].ing) as $r
            | finding("svc.netpol_blocks_all_ingress"; "high"; $obj;
                "No NetworkPolicy rule allows ingress to the backends of Service \($name) on \($where)"
                  + (if ($closed | length) < ($res | length) then " for \($closed | length) of \($res | length) pod(s)" else "" end);
                (["Backend pods are isolated for ingress by: \($r.policies | map(.name) | join(", "))",
                  "Default-deny ingress policies in \($ns): \(if ($dd_names | length) > 0 then $dd_names | join(", ") else "none" end)"]
                 + [$r.policies[] | select((.rules | length) > 0) | "\(.name): no rule allows \($where)"]
                 + ["Only traffic from each pod's own node (kubelet probes) gets through, so the pods can be Ready while every client times out"]);
                ["Confirm: kubectl get networkpolicy -n \($ns) -o yaml",
                 "Proposed (HUMAN-RUN): add a NetworkPolicy in \($ns) for the intended clients, in source control, with this spec: \({podSelector: {matchLabels: $sel}, policyTypes: ["Ingress"], ingress: [{from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": "<client-namespace>"}}, podSelector: {matchLabels: {"<client-label>": "<value>"}}}], ports: [{port: $res[0].port, protocol: $v.protocol}]}]} | tojson). Blast radius: the pods that peer matches can connect to these pods on \($where). Rollback: delete that policy."]; null)
          else
            ($iso[0].ing) as $r
            | finding("svc.netpol_isolated"; "info"; $obj;
                "Backends of Service \($name) are isolated for ingress; only the sources below are allowed on \($where)";
                (["Isolated for ingress by: \($r.policies | map(.name) | join(", "))",
                  "Default-deny ingress policies in \($ns): \(if ($dd_names | length) > 0 then $dd_names | join(", ") else "none" end)"]
                 + [$r.policies[] | . as $p | .rules[] | select(.ports_t > 0)
                    | "Allowed: \($p.name) rule \(.n): from \(.peers | join(" or ")); \(if (.ports | length) == 0 then "any port" else "ports \(.ports | join(", "))" end)"]);
                ["To check one client, re-run with --from-namespace NS --from-labels k=v (its pod labels)."]; null)
          end)
     else empty end),

    # Cluster DNS.
    (if $dd == null then empty
     elif ($dd | items | length) == 0 then empty
     else
       ($dd | items) as $deps
       | ([$deps[] | .spec.replicas // 1] | add) as $want_r
       | ([$deps[] | .status.availableReplicas // 0] | add) as $avail
       | ($dns_endpointslices[0]) as $de
       | (if $de == null then null else [$de | items[] | (.endpoints // [])[] | select(ep_ready)] | length end) as $dnsready
       | "deployment/kube-system/\($coredns.metadata.name)" as $dobj
       | if $avail == 0 or ($dnsready == 0 and (($de | items | length) > 0)) then
           finding("svc.dns_unavailable"; "critical"; $dobj;
             "Cluster DNS has no available replicas or ready endpoints, so Service names do not resolve";
             ["Deployment \($coredns.metadata.name): \($avail) of \($want_r) replica(s) available"]
              + (if $dnsready != null then ["kube-dns ready endpoints: \($dnsready)"] else [] end);
             ["Check the DNS pods: kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide",
              "Run the k8s-crashloop-triage skill for -n kube-system -l k8s-app=kube-dns if they restart or fail probes."]; "k8s-crashloop-triage")
         elif $avail < $want_r then
           finding("svc.dns_degraded"; "medium"; $dobj;
             "Cluster DNS runs \($avail) of \($want_r) replica(s); some lookups may be slow or fail";
             ["Deployment \($coredns.metadata.name): \($avail) of \($want_r) replica(s) available"]
              + (if $dnsready != null then ["kube-dns ready endpoints: \($dnsready)"] else [] end);
             ["Check the DNS pods: kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide"]; null)
         else empty end
     end)
  ]
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: null}) as $findings

# ------------------------------------------------------------- notes ----

| (($views | map(.sp.port) | first) // (($allports | first | .port) // 80)) as $probe_port
| (if $src != null then $src.namespace else $ns end) as $probe_ns
| (if $src != null and $src.pod_labels != null then " --labels=\($src.pod_labels | labels_text)" else "" end) as $probe_labels
| {
    title: "Service connectivity",
    findings: $findings,
    notes: ([
      "Service \($ns)/\($name): type \($type)"
        + (if $type == "ExternalName" then ", externalName \($svc.spec.externalName // "")"
           elif $headless then ", headless (clusterIP None)"
           else ", clusterIP \($svc.spec.clusterIP // "none")" end)
        + (if $has_sel then ", selector \($seltext)" else ", no selector" end)
        + "; ports: \(if ($allports | length) == 0 then "none" else ($allports | map(sp_text) | join("; ")) end).",
      (if $type != "ExternalName" and $has_sel then
         "Backends: \($backends | length) matching pod(s), \($ready | length) Ready"
         + (if $have_es then "; EndpointSlices: \($slices | length) slice(s), \([$all_eps[] | select(ep_ready)] | length) ready endpoint(s)." else "; EndpointSlices could not be read." end)
       else empty end),
      (if $pnra then "publishNotReadyAddresses is true: DNS and endpoints include pods that are not Ready, so readiness is not checked." else empty end),
      "In-cluster DNS name: \($fqdn) (cluster.local is the default cluster domain; yours may differ).",
      (if $dd == null then empty
       elif ($dd | items | length) == 0 then "No Deployment labeled k8s-app=kube-dns in kube-system; cluster DNS health was not checked."
       elif ([$findings[] | select(.id == "svc.dns_unavailable" or .id == "svc.dns_degraded")] | length) == 0 then
         "Cluster DNS: \($dd | items | map("\(.metadata.name) \(.status.availableReplicas // 0)/\(.spec.replicas // 1) available") | join(", "))."
       else empty end),
      (if $type == "ExternalName" or ($has_sel | not) or ($backends | length) == 0 then empty
       elif $tpols_raw == null then "NetworkPolicies in \($ns) could not be read, so policy evaluation was skipped."
       elif ($tpols | length) == 0 then "No NetworkPolicies in \($ns): ingress to the backends is not restricted by policy."
       elif $src == null and ([$findings[] | select(.id == "svc.netpol_isolated" or .id == "svc.netpol_blocks_all_ingress")] | length) == 0 then
         "No NetworkPolicy in \($ns) selects the backend pods for ingress."
       else empty end),
      (if $src != null and $spols_raw == null then
         "NetworkPolicies in the source namespace \($src.namespace) could not be read, so egress was not evaluated."
       elif $src != null and $src.ns_labels == null and $nsraw != null then
         "Namespace \($src.namespace) was not found; namespaceSelector rules were treated as undetermined."
       else empty end),
      (if $dns_eg == null or $dns_eg.isolated == 0 then empty
       elif $dns_eg.verdict == 1 then
         "Egress from the client may block DNS (UDP 53 to CoreDNS): " + ([$dns_eg | policy_lines("Egress")] | .[0:4] | join("; ")) + "."
       elif $dns_eg.verdict == 2 then
         "The client is isolated for egress, and DNS (UDP 53 to CoreDNS) is allowed."
       else empty end),
      (if ($tpols | length) > 0 or ($spols | length) > 0 then
         "NetworkPolicies take effect only if the cluster's network plugin enforces them."
       else empty end),
      ("In-pod DNS and connection tests need exec or run, which this read-only script never uses. "
       + "Proposed (HUMAN-RUN): kubectl run svc-probe -n \($probe_ns) --rm -i --restart=Never --image=registry.k8s.io/e2e-test-images/agnhost:2.55\($probe_labels) --command -- sh -c 'nslookup \($fqdn); /agnhost connect --timeout=3s \($fqdn):\($probe_port) && echo CONNECTED' "
       + "(prints DNS, TIMEOUT or REFUSED on failure). "
       + "Blast radius: one short-lived pod in namespace \($probe_ns)\(if $probe_labels != "" then " carrying the client's labels, so any Service that selects them may route traffic to it while it runs" else "" end); quotas and Pod Security admission apply. "
       + "Rollback (cleanup): --rm deletes it on exit; otherwise kubectl delete pod svc-probe -n \($probe_ns) --ignore-not-found.")
    ] | map(select(. != null)))
  }
