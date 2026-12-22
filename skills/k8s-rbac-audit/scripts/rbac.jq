# rbac.jq - audit Kubernetes RBAC for over-privileged subjects, dangling bindings
# and exposed tokens, and answer who-can questions, from RBAC objects alone.
# Inputs (from rbac-audit.sh via ro_report): $clusterroles, $clusterrolebindings,
# $roles, $rolebindings, $serviceaccounts, $pods (optional, null when missing),
# $options and $now. Output: {title, findings, notes} (common report schema).
# Secret objects are never read: every answer about Secrets comes from RBAC rules.
include "_k8s";

# ------------------------------------------------------------ helpers ----

def sev_rank: {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}[.] // 5;
def worst: map(select(. != null)) | sort_by(sev_rank) | (first // "info");
def is_high: . == "critical" or . == "high";
def has_el($x): any(.[]?; . == $x);
def is_system_name: (. // "") | startswith("system:");

# API group of well-known resources (null when unknown).
def default_group:
  {"pods": "", "services": "", "endpoints": "", "configmaps": "", "secrets": "",
   "serviceaccounts": "", "namespaces": "", "nodes": "", "persistentvolumes": "",
   "persistentvolumeclaims": "", "events": "", "limitranges": "", "resourcequotas": "",
   "replicationcontrollers": "", "podtemplates": "", "componentstatuses": "",
   "bindings": "", "users": "", "groups": "",
   "deployments": "apps", "replicasets": "apps", "statefulsets": "apps",
   "daemonsets": "apps", "controllerrevisions": "apps",
   "jobs": "batch", "cronjobs": "batch",
   "horizontalpodautoscalers": "autoscaling", "poddisruptionbudgets": "policy",
   "networkpolicies": "networking.k8s.io", "ingresses": "networking.k8s.io",
   "ingressclasses": "networking.k8s.io",
   "roles": "rbac.authorization.k8s.io", "rolebindings": "rbac.authorization.k8s.io",
   "clusterroles": "rbac.authorization.k8s.io", "clusterrolebindings": "rbac.authorization.k8s.io",
   "storageclasses": "storage.k8s.io", "volumeattachments": "storage.k8s.io",
   "csidrivers": "storage.k8s.io", "csinodes": "storage.k8s.io",
   "customresourcedefinitions": "apiextensions.k8s.io",
   "mutatingwebhookconfigurations": "admissionregistration.k8s.io",
   "validatingwebhookconfigurations": "admissionregistration.k8s.io",
   "validatingadmissionpolicies": "admissionregistration.k8s.io",
   "validatingadmissionpolicybindings": "admissionregistration.k8s.io",
   "apiservices": "apiregistration.k8s.io", "leases": "coordination.k8s.io",
   "endpointslices": "discovery.k8s.io", "certificatesigningrequests": "certificates.k8s.io",
   "priorityclasses": "scheduling.k8s.io", "runtimeclasses": "node.k8s.io",
   "tokenreviews": "authentication.k8s.io", "uids": "authentication.k8s.io",
   "subjectaccessreviews": "authorization.k8s.io",
   "selfsubjectaccessreviews": "authorization.k8s.io",
   "selfsubjectrulesreviews": "authorization.k8s.io"}[.];

# Cluster-scoped resources: a RoleBinding never grants access to them.
def cluster_scoped($group; $res):
  ({"": ["nodes", "persistentvolumes", "componentstatuses", "users", "groups"],
    "rbac.authorization.k8s.io": ["clusterroles", "clusterrolebindings"],
    "storage.k8s.io": ["storageclasses", "volumeattachments", "csidrivers", "csinodes", "volumeattributesclasses"],
    "apiextensions.k8s.io": ["customresourcedefinitions"],
    "apiregistration.k8s.io": ["apiservices"],
    "admissionregistration.k8s.io": ["mutatingwebhookconfigurations", "validatingwebhookconfigurations",
      "validatingadmissionpolicies", "validatingadmissionpolicybindings",
      "mutatingadmissionpolicies", "mutatingadmissionpolicybindings"],
    "networking.k8s.io": ["ingressclasses", "ipaddresses", "servicecidrs"],
    "scheduling.k8s.io": ["priorityclasses"],
    "node.k8s.io": ["runtimeclasses"],
    "certificates.k8s.io": ["certificatesigningrequests", "clustertrustbundles"],
    "flowcontrol.apiserver.k8s.io": ["flowschemas", "prioritylevelconfigurations"],
    "authentication.k8s.io": ["tokenreviews", "selfsubjectreviews", "uids", "userextras"],
    "authorization.k8s.io": ["subjectaccessreviews", "selfsubjectaccessreviews", "selfsubjectrulesreviews"]}[$group // "-"] // [])
  | has_el($res | split("/") | .[0]);

# Does one PolicyRule (input) allow $verb on $group/$res ("pods" or "pods/exec")?
# Mirrors upstream RBAC: "*" matches any verb, group or resource, and "*/sub"
# matches that subresource of any resource ("pods/*" is not a wildcard).
# A null $group (unknown API group) matches rules for any group.
def rule_allows($verb; $group; $res):
  ($res | split("/")) as $p
  | (if ($p | length) > 1 then ($p[1:] | join("/")) else "" end) as $sub
  | ((.verbs // []) | any(.[]; . == "*" or . == $verb))
    and ($group == null or ((.apiGroups // []) | any(.[]; . == "*" or . == $group)))
    and ((.resources // []) | any(.[]; . == "*" or . == $res or ($sub != "" and . == "*/" + $sub)));

# Rules of a grant (input) that allow $verb on $group/$res: [{rule, names}].
# A RoleBinding grants only namespaced resources (bind on clusterroles is the
# exception: it is checked in the binding's namespace). resourceNames never
# restrict top-level create or deletecollection, so such rules do not count.
def matches($verb; $group; $res):
  . as $g
  | if $g.bns != null and cluster_scoped($group; $res) and (($verb == "bind" and $res == "clusterroles") | not) then []
    else
      [ $g.rules[] | select(rule_allows($verb; $group; $res))
        | ((.resourceNames // []) | map(tostring)) as $n
        | select(($n | length) == 0
                 or ((($verb == "create" and ($res | contains("/") | not)) or $verb == "deletecollection") | not))
        | {rule: ., names: $n} ]
    end;

# [{rule, names}] -> null (no access), or {limited, names}.
def access:
  if length == 0 then null
  elif any(.[]; (.names | length) == 0) then {limited: false, names: []}
  else {limited: true, names: (map(.names[]) | unique)}
  end;

def names_text($a): if $a.limited then " (only \($a.names | join(", ")))" else "" end;

def group_label: if . == "" then "core" else . end;

def fmt_rule:
  if ((.nonResourceURLs // []) | length) > 0 then
    "\((.verbs // []) | join(",")) on non-resource URLs \(.nonResourceURLs | join(","))"
  else
    "\((.verbs // []) | join(",")) on \((.resources // []) | join(",")) [\((.apiGroups // []) | map(group_label) | join(","))]"
    + (if ((.resourceNames // []) | length) > 0 then " only names \(.resourceNames | join(","))" else "" end)
  end;

def rules_text:
  if (.role_found | not) then "the role does not exist"
  elif (.rules | length) == 0 then "no rules"
  else .rules | map(fmt_rule) | join("; ")
  end;

# Like rules_text, but at most three rules.
def rules_brief:
  if (.role_found | not) or (.rules | length) <= 3 then rules_text
  else (.rules[0:3] | map(fmt_rule) | join("; ")) + "; and \((.rules | length) - 3) more rule(s)"
  end;

# Subject of a binding -> {kind, name, namespace, key, object, display}. A
# ServiceAccount without a namespace defaults to the RoleBinding's namespace.
def subject_view($bns):
  (.kind // "") as $k | (.name // "") as $n
  | (if $k == "User" and ($n | test("^system:serviceaccount:[^:]+:[^:]+$")) then
       {kind: "ServiceAccount", name: ($n | split(":") | .[3]), namespace: ($n | split(":") | .[2])}
     elif $k == "ServiceAccount" then
       {kind: $k, name: $n, namespace: (if (.namespace // "") != "" then .namespace else ($bns // "") end)}
     else {kind: $k, name: $n, namespace: null}
     end)
  | . + (if .kind == "ServiceAccount" then
           {key: "ServiceAccount:\(.namespace)/\(.name)", object: "serviceaccount/\(.namespace)/\(.name)",
            display: "ServiceAccount \(.namespace)/\(.name)"}
         else
           {key: "\(.kind):\(.name)", object: "\(.kind | ascii_downcase)/\(.name)", display: "\(.kind) \(.name)"}
         end);

def broad_meaning:
  if .kind == "User" and .name == "system:anonymous" then "requests without credentials"
  elif .kind == "Group" and .name == "system:unauthenticated" then "every unauthenticated request"
  elif .kind == "Group" and .name == "system:authenticated" then "every authenticated user and ServiceAccount"
  else null
  end;

# Built-in identities: system: users and groups (system:masters, system:nodes,
# ...) and kubeadm's kubeadm:cluster-admins group (its admin.conf credential).
# The broad groups and the system:serviceaccounts groups are always audited.
def builtin_subject:
  (.kind == "Group" and .name == "kubeadm:cluster-admins")
  or (.kind != "ServiceAccount" and (.name | is_system_name) and (broad_meaning == null)
      and (((.name // "") | startswith("system:serviceaccounts")) | not));

# Effective rules of a Role or ClusterRole (input, may be null). Aggregated
# ClusterRoles normally carry the rules the controller filled in; when they are
# empty, they are resolved from the aggregationRule label selectors.
def role_rules($crs; $depth):
  if . == null then []
  elif ((.rules // []) | length) > 0 then .rules
  elif .aggregationRule != null and $depth > 0 then
    . as $r
    | [ $crs[] | . as $c | select($c.metadata.name != $r.metadata.name)
        | select(any(($r.aggregationRule.clusterRoleSelectors // [])[]; selector_matches($c.metadata.labels)))
        | role_rules($crs; $depth - 1)[] ] | unique
  else []
  end;

# Capabilities granted by one binding's role (input: binding), independent of
# its subjects. cluster-admin and full wildcards imply every narrower check.
def binding_caps:
  . as $g
  | [$g.rules[] | select(((.resources // []) | length) > 0)] as $rr
  | ($g.rkind == "ClusterRole" and $g.rname == "cluster-admin") as $ca
  | ([$rr[] | select(((.verbs // []) | has_el("*")) and ((.resources // []) | has_el("*")) and ((.apiGroups // []) | has_el("*")))] | length > 0) as $fullw
  | [ (if $ca then {id: "rbac.cluster_admin", full: true, severity: (if $g.cw then "critical" else "high" end), text: $g.path}
       else empty end),
      (if $ca then empty
       else
         [$rr[] | select(((.verbs // []) | has_el("*")) or ((.resources // []) | has_el("*")) or ((.apiGroups // []) | has_el("*")))] as $w
         | if ($w | length) == 0 then empty
           else
             {id: "rbac.wildcard", full: $fullw,
              severity: (if $fullw then (if $g.cw then "critical" else "high" end)
                         elif any($w[]; ((.verbs // []) | has_el("*")) or ((.resources // []) | has_el("*"))) then (if $g.cw then "high" else "medium" end)
                         else "low" end),
              text: "\($g.path): \($w | map(fmt_rule) | join("; "))"}
           end
       end),
      (if $ca or $fullw then empty
       else
         ([("get", "list", "watch") as $v | {v: $v, a: ($g | matches($v; ""; "secrets") | access)} | select(.a != null)]
          | if length == 0 then empty
            else all(.[]; .a.limited) as $lim
              | {id: "rbac.secrets_read", limited: $lim,
                 severity: (if $lim then "low" elif $g.cw or $g.bns == "kube-system" then "high" else "medium" end),
                 text: "\($g.path): \(map(.v) | join(", ")) secrets\(if $lim then names_text({limited: true, names: (map(.a.names[]) | unique)}) else "" end)"}
            end),
         ([{v: "escalate", g: "rbac.authorization.k8s.io", r: "roles"}, {v: "escalate", g: "rbac.authorization.k8s.io", r: "clusterroles"},
           {v: "bind", g: "rbac.authorization.k8s.io", r: "roles"}, {v: "bind", g: "rbac.authorization.k8s.io", r: "clusterroles"},
           {v: "impersonate", g: "", r: "users"}, {v: "impersonate", g: "", r: "groups"},
           {v: "impersonate", g: "", r: "serviceaccounts"}, {v: "impersonate", g: "authentication.k8s.io", r: "uids"}]
          | map(. as $c | . + {a: ($g | matches($c.v; $c.g; $c.r) | access)}) | map(select(.a != null))
          | if length == 0 then empty
            else {id: "rbac.escalation_verbs", verbs: (map(.v) | unique),
                  severity: (if all(.[]; .a.limited) then "medium" else "high" end),
                  text: "\($g.path): \(map("\(.v) \(.r)" + names_text(.a)) | join(", "))"}
            end),
         ([("pods/attach", "pods/exec") as $r | ("create", "get") as $v
           | {v: $v, r: $r, a: ($g | matches($v; ""; $r) | access)} | select(.a != null)]
          | if length == 0 then empty
            else any(.[]; .v == "create") as $cr
              | {id: "rbac.pod_exec", severity: (if $cr then "high" else "medium" end),
                 text: ("\($g.path): \(group_by(.r) | map("\(.[0].r) (\(map(.v + names_text(.a)) | join(", ")))") | join(", "))"
                   + (if $cr then ""
                      else "; get alone opens exec and attach sessions over WebSockets unless the API server requires create (AuthorizePodWebsocketUpgradeCreatePermission, on by default since Kubernetes 1.35)" end))}
            end),
         (($g | matches("create"; ""; "serviceaccounts/token") | access) as $a
          | if $a == null then empty
            else {id: "rbac.token_create", severity: (if $a.limited then "medium" else "high" end),
                  text: "\($g.path): create serviceaccounts/token\(names_text($a))"}
            end),
         ([("get", "create", "update", "patch", "delete") as $v
           | select(($g | matches($v; ""; "nodes/proxy") | length) > 0) | $v]
          | if length == 0 then empty
            else {id: "rbac.nodes_proxy", severity: "high", text: "\($g.path): \(join(", ")) nodes/proxy"}
            end),
         (if $g.cw or $g.bns == "kube-system" then
            ([(["", "pods"], ["", "replicationcontrollers"], ["apps", "deployments"], ["apps", "daemonsets"],
               ["apps", "statefulsets"], ["apps", "replicasets"], ["batch", "jobs"], ["batch", "cronjobs"]) as $c
              | select(($g | matches("create"; $c[0]; $c[1]) | length) > 0) | $c[1]]
             | if length == 0 then empty
               else {id: "rbac.kube_system_workloads", severity: "high",
                     text: "\($g.path): create \(join(", "))\(if $g.cw then " in every namespace, kube-system included" else "" end)"}
               end)
          else empty end)
       end)
    ];

def where_text:
  if any(.[]; .g.cw) then "in all namespaces"
  else (map(.g.bns) | unique) as $n
    | if ($n | length) == 1 then "in namespace \($n[0])" else "in namespaces \($n | join(", "))" end
  end;

def finding_title($id; $s; $hs):
  ($hs | where_text) as $where
  | if $id == "rbac.cluster_admin" then "\($s.display) is bound to cluster-admin \($where)"
    elif $id == "rbac.wildcard" then
      (if any($hs[]; .full) then "\($s.display) is granted every verb on every resource through wildcards \($where)"
       else "\($s.display) has wildcard verbs, resources or API groups \($where)" end)
    elif $id == "rbac.secrets_read" then
      "\($s.display) can read Secrets \($where)" + (if all($hs[]; .limited) then " (only named Secrets)" else "" end)
    elif $id == "rbac.escalation_verbs" then
      "\($s.display) holds privilege-escalation verbs (\([$hs[].verbs[]] | unique | join(", "))) \($where)"
    elif $id == "rbac.pod_exec" then "\($s.display) can exec into or attach to pods \($where)"
    elif $id == "rbac.token_create" then "\($s.display) can create tokens for ServiceAccounts \($where)"
    elif $id == "rbac.nodes_proxy" then "\($s.display) can reach the kubelet API through nodes/proxy, which allows exec in any container on the node"
    elif $id == "rbac.kube_system_workloads" then "\($s.display) can create pods or workloads in kube-system"
    elif $id == "rbac.anonymous_access" then
      "\($s.display) (\($hs[0].meaning)) is granted \($hs | map(.g.role) | unique | join(", ")) \($where)"
    elif $id == "rbac.default_sa_bound" then
      "The default ServiceAccount of namespace \($s.namespace) has RBAC bindings, which every pod without its own serviceAccountName inherits"
    else "\($s.display): \($id)"
    end;

# Unique values in first-seen order.
def uniq_keep: reduce .[] as $x ([]; if has_el($x) then . else . + [$x] end);

def save_hint($cmd): "Rollback: save the object first (\($cmd) > backup.yaml) and re-apply that file.";

def read_cmds($hs):
  "Read the bindings and roles: " + ([$hs[] | .g.get_cmd, .g.role_cmd] | uniq_keep | .[0:6] | join("; "));

# HUMAN-RUN proposal for a change to the granting role(s). Built-in default
# roles (admin, edit, view, ...) are restored by the API server, so for those
# the proposal is to bind a narrower role instead.
def role_change($hs; $change; $blast):
  ($hs | map(.g)) as $gs
  | ($gs | map(select(.role_default | not))) as $own
  | ($gs | map(select(.role_default))) as $dflt
  | (if ($own | length) > 0 then
       ["Proposed (HUMAN-RUN): edit \($own | map(.role) | uniq_keep | join(", ")) to \($change), and apply the change from source control. Blast radius: \($blast) \(save_hint($own[0].role_cmd))"]
     else [] end)
    + (if ($dflt | length) > 0 then
         ["\($dflt | map(.role) | uniq_keep | join(", ")) is a built-in default role that the API server restores at startup, so do not edit it. Proposed (HUMAN-RUN): bind a narrower custom role instead and delete \($dflt | map(.binding) | uniq_keep | join(", ")). Blast radius: \($blast) \(save_hint($dflt[0].get_cmd))"]
       else [] end);

def finding_next($id; $s; $hs):
  read_cmds($hs) as $read
  | ($hs[0].g.get_cmd) as $bcmd
  | if $id == "rbac.cluster_admin" and $s.key == "Group:kubeadm:cluster-admins" then
      [$read,
       "Keep the list of people and systems that can read /etc/kubernetes/admin.conf on control-plane nodes short, and use personal, narrower credentials for day-to-day work."]
    elif $id == "rbac.cluster_admin" then
      [$read,
       "RBAC objects show what is allowed, not what is used: check the API server audit log or the workload's code for the calls \($s.display) really makes before narrowing it.",
       "Proposed (HUMAN-RUN): replace the cluster-admin binding with a Role that lists only the verbs and resources it uses, bound by a RoleBinding in the namespace where it works, then delete \($hs | map(.g.binding) | uniq_keep | join(", ")). Blast radius: every API call by \($s.display) outside the new rules fails with 403 Forbidden. \(save_hint($bcmd))"]
    elif $id == "rbac.wildcard" then
      [$read,
       "Wildcards also grant every resource and verb added later by upgrades and CRDs; list the explicit verbs, resources and API groups instead."]
      + role_change($hs; "replace the wildcards with explicit rules"; "every subject bound to the role loses the permissions that are not listed.")
    elif $id == "rbac.secrets_read" then
      [$read,
       "A workload that only mounts a Secret as a volume or environment variable needs no RBAC on Secrets at all.",
       "list and watch return the data of every Secret in scope; if API reads are needed, keep only get and restrict it with resourceNames."]
      + role_change($hs; "narrow the Secrets rule to verbs [get] with resourceNames listing the Secrets it needs"; "\($s.display) can no longer read other Secrets, and code that lists Secrets fails with 403.")
    elif $id == "rbac.escalation_verbs" then
      [$read,
       "escalate lets a subject create or edit roles with permissions it does not hold, bind lets it bind roles it does not hold, and impersonate lets it act as another user, group or ServiceAccount.",
       "Keep these verbs for RBAC administrators; a controller that must bind roles should name them with resourceNames."]
      + role_change($hs; "remove the \([$hs[].verbs[]] | unique | join(", ")) verb(s)"; "\($s.display) can no longer grant or assume permissions beyond its own.")
    elif $id == "rbac.pod_exec" then
      [$read,
       "exec and attach run commands inside the pods in scope, so the subject can read their files, environment and mounted ServiceAccount tokens."]
      + role_change($hs; "remove pods/exec and pods/attach (grant debugging access separately, for a limited time)"; "kubectl exec and attach by \($s.display) fail with 403.")
    elif $id == "rbac.token_create" then
      [$read,
       "create on serviceaccounts/token mints a token for any ServiceAccount in scope (TokenRequest API), so the subject can act as all of them."]
      + role_change($hs; "remove the serviceaccounts/token rule, or restrict it with resourceNames to the ServiceAccounts that need it"; "token requests by \($s.display) for other ServiceAccounts fail with 403.")
    elif $id == "rbac.nodes_proxy" then
      [$read,
       "GET on nodes/proxy reaches the kubelet's exec and attach endpoints over WebSockets, so it is not a read-only permission.",
       "For monitoring, grant nodes/metrics and nodes/stats instead; the kubelet authorizes those endpoints separately."]
      + role_change($hs; "replace nodes/proxy with nodes/metrics and nodes/stats"; "tools that read other kubelet endpoints through the proxy fail with 403.")
    elif $id == "rbac.kube_system_workloads" then
      [$read,
       "A pod created in kube-system can run as any kube-system ServiceAccount, several of which are highly privileged, and read its token.",
       "Proposed (HUMAN-RUN): deploy the subject's workloads to their own namespace and bind the role there with a RoleBinding, then delete \($hs | map(.g.binding) | uniq_keep | join(", ")). Blast radius: workload creation by \($s.display) outside that namespace fails with 403. \(save_hint($bcmd))"]
    elif $id == "rbac.anonymous_access" then
      [$read,
       "This group covers \($hs[0].meaning); a binding to it is a binding to everyone in that set.",
       "Proposed (HUMAN-RUN): delete \($hs | map(.g.binding) | uniq_keep | join(", ")), or bind the role to the specific users, groups or ServiceAccounts that need it. Blast radius: clients that relied on this access get 401 or 403. \(save_hint($bcmd))"]
    elif $id == "rbac.default_sa_bound" then
      [$read,
       "Every pod in namespace \($s.namespace) that does not set serviceAccountName runs as this ServiceAccount and inherits these permissions.",
       "Proposed (HUMAN-RUN): create a dedicated ServiceAccount for the workload that needs the role, set serviceAccountName in its pod template, and move the binding to it. Blast radius: pods that still use the default ServiceAccount lose these permissions. \(save_hint($bcmd))"]
    else [$read]
    end;

# ---------------------------------------------------------------- main ----

($options[0] // {}) as $opt
| ($opt.namespace // "") as $ns
| ($opt.include_system == true) as $incsys
| ($clusterroles[0] | items) as $crs
| ($roles[0] | items) as $rls
| ($serviceaccounts[0] | items) as $sas
| ($crs | map({key: .metadata.name, value: .}) | from_entries) as $crmap
| ($rls | map({key: "\(.metadata.namespace)/\(.metadata.name)", value: .}) | from_entries) as $rolemap
| ($sas | map({key: "\(.metadata.namespace)/\(.metadata.name)", value: .}) | from_entries) as $samap
| (if $opt.subject == null then null else ($opt.subject | subject_view(null)) end) as $want
| ($pods[0] != null) as $have_pods
| ($pods[0] | items | map(select(is_active_pod))) as $apods_all
| ($apods_all | map(select($ns == "" or .metadata.namespace == $ns))) as $apods
| (reduce $apods_all[] as $p ({};
    .["ServiceAccount:\($p.metadata.namespace)/\($p.spec.serviceAccountName // $p.spec.serviceAccount // "default")"] += [$p.metadata.name])) as $sa_pods

# Every binding with its resolved role and capabilities.
| [ ($clusterrolebindings[0] | items[] | {b: ., bns: null}),
    ($rolebindings[0] | items[] | {b: ., bns: .metadata.namespace}) ]
  | map(
      .b as $b | .bns as $bns
      | ($b.roleRef.kind // "") as $rk | ($b.roleRef.name // "") as $rn
      | (if $rk == "ClusterRole" then $crmap[$rn]
         elif $rk == "Role" and $bns != null then $rolemap["\($bns)/\($rn)"]
         else null end) as $role
      | {name: $b.metadata.name, bns: $bns, cw: ($bns == null),
         binding: (if $bns == null then "ClusterRoleBinding \($b.metadata.name)" else "RoleBinding \($bns)/\($b.metadata.name)" end),
         object: (if $bns == null then "clusterrolebinding/\($b.metadata.name)" else "rolebinding/\($bns)/\($b.metadata.name)" end),
         get_cmd: (if $bns == null then "kubectl get clusterrolebinding \($b.metadata.name) -o yaml"
                   else "kubectl get rolebinding \($b.metadata.name) -n \($bns) -o yaml" end),
         rkind: $rk, rname: $rn, role: "\($rk) \($rn)",
         role_cmd: (if $rk == "ClusterRole" then "kubectl get clusterrole \($rn) -o yaml" else "kubectl get role \($rn) -n \($bns) -o yaml" end),
         role_found: ($role != null),
         role_default: ((($role.metadata.labels // {})["kubernetes.io/bootstrapping"] // "") == "rbac-defaults"),
         agg_fallback: ($role != null and (($role.rules // []) | length) == 0 and $role.aggregationRule != null),
         rules: ($role | role_rules($crs; 3)),
         scope: (if $bns == null then "all namespaces" else "namespace \($bns)" end),
         system_binding: (($rn | is_system_name)
                          or ((($b.metadata.labels // {})["kubernetes.io/bootstrapping"] // "") == "rbac-defaults")),
         subjects: [($b.subjects // [])[] | subject_view($bns)]}
      | . + {path: "\(.binding) -> \(.role) (\(.scope))"}
      | . + {caps: binding_caps})
  as $bindings

# One grant per (binding, subject).
| [ $bindings[] | . as $b | .subjects[] | . as $s
    | ($b | del(.subjects)) + {subject: $s,
        missing: ($s.kind == "ServiceAccount" and $samap["\($s.namespace)/\($s.name)"] == null),
        builtin: ($b.system_binding or ($s | builtin_subject))} ] as $grants
| def shown: $incsys or (.builtin | not) or ($want != null and .subject.key == $want.key);

# ----------------------------------------------------------- who-can ----
  if $opt.who_can != null then
    ($opt.who_can.verb) as $wv
    | ($opt.who_can.resource | split("/")) as $sp
    | ($sp[0] | split(".")) as $dp
    | (if ($dp | length) > 1
       then ($dp[1:] | join(".") | sub("^v[0-9]+((alpha|beta)[0-9]+)?\\."; "") | sub("^v[0-9]+((alpha|beta)[0-9]+)?$"; "")
             | if . == "core" then "" else . end)
       else null end) as $explicit
    | ($dp[0]) as $base
    | (if $explicit != null then $explicit else ($base | default_group) end) as $wg
    | (if ($sp | length) > 1 then ($sp[1:] | join("/")) else "" end) as $wsub
    | (if $wsub == "" then $base else "\($base)/\($wsub)" end) as $wres
    | ($base + (if ($wg // "") != "" then "." + $wg else "" end) + (if $wsub != "" then "/" + $wsub else "" end)) as $display
    | (if cluster_scoped($wg; $wres) then "cluster-wide" elif $ns != "" then "in namespace \($ns)" else "in any namespace" end) as $wscope
    | [ $grants[] | select($ns == "" or .cw or .bns == $ns)
        | . as $g | ($g | matches($wv; $wg; $wres)) as $m
        | select(($m | length) > 0) | {g: $g, m: $m} ] as $wh
    | ($wh | map(select(.g | shown | not)) | map(.g.subject.key) | unique | length) as $whidden
    | [ $wh[] | select(.g | shown) | select($want == null or .g.subject.key == $want.key) ]
    | group_by(.g.subject.key)
    | map(
        . as $hs | $hs[0].g.subject as $s
        | ([$hs[].m[]] | access) as $a
        | (if cluster_scoped($wg; $wres) then ""
           elif $ns != "" then " in namespace \($ns)"
           elif any($hs[]; .g.cw) then " in all namespaces"
           else ($hs | map(.g.bns) | unique) as $n | " in namespace\(if ($n | length) > 1 then "s" else "" end) \($n | join(", "))"
           end) as $where
        | {id: "rbac.who_can", severity: "info", object: $s.object,
           title: ("\($s.display) can \($wv) \($display)\($where)\(names_text($a))"
             + (if $hs[0].g.missing then " (the ServiceAccount does not exist yet)" else "" end)),
           evidence: ([$hs[] | "\(.g.path): \(.m | map(.rule | fmt_rule) | join("; "))"] | unique),
           next_steps: [], route_to: null, excerpt: null})
    | sort_by(.object) as $wf
    | {title: "RBAC who-can: \($wv) \($display)",
       findings: $wf,
       notes: ([
         "\($wf | length) subject(s) can \($wv) \($display) \($wscope)"
           + (if $want != null then " (filtered to \($want.display))" else "" end)
           + ", computed from \($bindings | length) binding(s) without impersonation (like kubectl-who-can).",
         (if $explicit == null and $wg == null then
            "The API group of \"\($base)\" is not in the built-in table, so rules for any API group were matched; pass RESOURCE.GROUP (for example \($base).example.com) to be exact."
          elif $explicit == null and $wg != "" then
            "Resolved \($base) to API group \($wg); pass RESOURCE.GROUP to choose another group."
          else empty end),
         (if $incsys then "Built-in identities and roles (system: subjects and ClusterRoles, default bindings, kubeadm:cluster-admins) are included (--include-system)."
          else "\($whidden) built-in subject(s) (system: users and groups, system: roles, kubeadm:cluster-admins) with this access are not listed (pass --include-system to show them)." end),
         "Group members come from the authenticator and cannot be listed from RBAC; other authorizers (Node, webhook) can allow more."
       ])}

# ------------------------------------------------------------- audit ----
  else
    # Problems per (subject, finding id), from every grant to an existing subject.
    [ $grants[] | select(.missing | not) | . as $g
      | ( ($g.caps[]),
          (($g.subject | broad_meaning) as $bm
           | if $bm == null then empty
             else ([$g.rules[] | select((.resources // []) | any(.[]; test("^selfsubject(access|rules)?reviews$") | not))] | length > 0) as $real
               | {id: "rbac.anonymous_access", meaning: $bm,
                  severity: (if ($real | not) then "low" elif $g.subject.name == "system:authenticated" then "high" else "critical" end),
                  text: "\($g.path): \($g | rules_brief)"}
             end),
          (if $g.subject.kind == "ServiceAccount" and $g.subject.name == "default"
           then {id: "rbac.default_sa_bound", severity: "medium", text: $g.path} else empty end) )
      | . + {g: $g} ] as $hits
    | ($hits | map(select(.g | shown | not)) | map(.id + "|" + .g.subject.key) | unique | length) as $hidden_subj
    | [ $hits[] | select(.g | shown) ]
    | group_by(.id + "|" + .g.subject.key)
    | map(
        . as $hs | $hs[0].id as $id | $hs[0].g.subject as $s
        | {id: $id, severity: ($hs | map(.severity) | worst), object: $s.object,
           title: finding_title($id; $s; $hs),
           evidence: (($hs | map(.text) | unique)
             + (if $id == "rbac.cluster_admin" and $s.key == "Group:kubeadm:cluster-admins" then
                  ["kubeadm creates this binding for the group in its admin.conf credential: it is the cluster's break-glass administrator access, so keep it and protect that file instead."]
                else [] end)
             + (if any($hs[]; .full == true) then
                  ["These rules also allow everything the narrower checks look for (reading Secrets, escalate, bind and impersonate, exec, token creation, creating workloads), so those are not listed separately."]
                else [] end)
             + (if $s.kind == "ServiceAccount" and $have_pods and $id != "rbac.anonymous_access" then
                  (($sa_pods[$s.key] // []) | if length == 0 then ["No running pod uses this ServiceAccount."]
                   else ["Running pods using it: \(sort | .[0:5] | join(", "))\(if length > 5 then " and \(length - 5) more" else "" end)"] end)
                else [] end)),
           next_steps: finding_next($id; $s; $hs), route_to: null, excerpt: null,
           _key: $s.key, _ns: ([$s.namespace // empty] + ($hs | map(.g.bns // empty)) | unique)})
    as $subject_findings

    # Dangling bindings: missing ServiceAccount subjects or a missing role.
    | [ $bindings[] | . as $b
        | ([.subjects[] | select(.kind == "ServiceAccount" and $samap["\(.namespace)/\(.name)"] == null)]) as $miss
        | select(($miss | length) > 0)
        | {id: "rbac.dangling_subject",
           severity: (if any($b.caps[]; .severity | is_high) then "high" else "medium" end),
           object: $b.object,
           title: "\($b.binding) grants \($b.role) to \($miss | map(.display) | join(", ")), which does not exist",
           evidence: (["Missing subject(s): \($miss | map(.display) | join(", "))",
                       "\($b.path) would grant: \($b | rules_brief)"]
                      + ($b.caps | map("Would allow: \(.id) (\(.severity))"))),
           next_steps: ["Read the binding: \($b.get_cmd)",
             "Anyone allowed to create ServiceAccounts in \($miss | map(.namespace) | unique | join(", ")) can create \($miss | map(.name) | unique | join(", ")) and receive these permissions at once; a ServiceAccount deleted and re-created later inherits them too.",
             "Proposed (HUMAN-RUN): delete the binding, or remove the missing subject from it. Blast radius: none today, because the ServiceAccount does not exist. \(save_hint($b.get_cmd))"],
           route_to: null, excerpt: null,
           _builtin: $b.system_binding, _keys: ($miss | map(.key)),
           _ns: ([$b.bns // empty] + ($miss | map(.namespace)) | unique)} ] as $dangling_subj
    | [ $bindings[] | select(.role_found | not) | . as $b
        | {id: "rbac.dangling_role", severity: "low", object: $b.object,
           title: "\($b.binding) references \($b.role), which does not exist",
           evidence: ["Subjects: \(if ($b.subjects | length) == 0 then "none" else ($b.subjects | map(.display) | join(", ")) end)",
                      "Nothing is granted today, but creating a \($b.rkind) named \($b.rname)\(if $b.bns != null and $b.rkind == "Role" then " in namespace \($b.bns)" else "" end) grants it to these subjects at once."],
           next_steps: ["Read the binding: \($b.get_cmd)",
             "Proposed (HUMAN-RUN): delete the binding if the role was removed on purpose, or restore the role from source control. Blast radius: none today, because the role does not exist. \(save_hint($b.get_cmd))"],
           route_to: null, excerpt: null,
           _builtin: ($b.system_binding or (($b.subjects | length) > 0 and all($b.subjects[]; builtin_subject))),
           _keys: ($b.subjects | map(.key)),
           _ns: ([$b.bns // empty] + ($b.subjects | map(.namespace // empty)) | unique)} ] as $dangling_role
    | ($dangling_subj + $dangling_role) as $dangling_all
    | ($dangling_all | map(select($incsys or (._builtin | not) or ($want != null and (._keys | has_el($want.key)))))) as $dangling
    | (($dangling_all | length) - ($dangling | length)) as $hidden_dangling

    # Running pods that mount a token for a ServiceAccount with critical or high
    # findings, directly or through the system:serviceaccounts groups. Grants to
    # system:authenticated are left to rbac.anonymous_access: any credential has them.
    | ($subject_findings | map(select(.severity | is_high))) as $hi
    | [ $apods[]
        | . as $p
        | ($p.metadata.namespace) as $pns
        | ($p.spec.serviceAccountName // $p.spec.serviceAccount // "default") as $san
        | "ServiceAccount:\($pns)/\($san)" as $sakey
        | $samap["\($pns)/\($san)"] as $sa
        | ([($p.spec.volumes // [])[] | select(any((.projected.sources // [])[]; .serviceAccountToken != null)) | .name]) as $vols
        | (if $p.spec.automountServiceAccountToken != null then {auto: $p.spec.automountServiceAccountToken, src: "the pod spec"}
           elif $sa != null and $sa.automountServiceAccountToken != null then {auto: $sa.automountServiceAccountToken, src: "the ServiceAccount"}
           else {auto: true, src: null} end) as $am
        | select($am.auto or ($vols | length) > 0)
        | ([$sakey, "Group:system:serviceaccounts", "Group:system:serviceaccounts:\($pns)"]) as $keys
        | ([$hi[] | select(._key as $k | $keys | has_el($k))]) as $why
        | select(($why | length) > 0)
        | ($p | owner_workload) as $own
        | {pod: $p.metadata.name, phase: ($p.status.phase // "Unknown"), ns: $pns, san: $san, sakey: $sakey,
           object: (if $own == null then ($p | pod_ref) else "\($own.kind | ascii_downcase)/\($pns)/\($own.name)" end),
           display: (if $own == null then "Pod \($pns)/\($p.metadata.name) mounts" else "Pods of \($own.kind) \($pns)/\($own.name) mount" end),
           token: (if ($vols | length) > 0 then "API token mounted from projected volume \($vols | join(", "))"
                   elif $am.src == null then "API token automounted: automountServiceAccountToken is unset on the pod and the ServiceAccount (default true)"
                   else "API token automounted: automountServiceAccountToken is true on \($am.src)" end),
           why: $why} ]
    | group_by(.object + "|" + .sakey)
    | map(
        . as $ps | $ps[0] as $f
        | ($f.why | map(.severity) | worst) as $sev
        | {id: "rbac.pod_privileged_token", severity: $sev, object: $f.object,
           title: "\($f.display) the API token of ServiceAccount \($f.ns)/\($f.san), which has \($sev) RBAC findings",
           evidence: (["Pods: \($ps | map("\(.pod) (\(.phase))") | sort | .[0:5] | join(", "))\(if ($ps | length) > 5 then " and \(($ps | length) - 5) more" else "" end)",
                       $f.token]
                      + ($f.why | map("\(.id) (\(.severity)): \(.title)"))),
           next_steps: ["Any process in these pods, including an attacker after a remote-code-execution bug, can read the token at /var/run/secrets/kubernetes.io/serviceaccount/token and call the API as ServiceAccount \($f.ns)/\($f.san).",
             "If the application never calls the Kubernetes API, it does not need the token.",
             "Proposed (HUMAN-RUN): set automountServiceAccountToken: false in the pod template (or give the workload a dedicated ServiceAccount with only the rules it uses) and roll it out from source control. Blast radius: the pods restart, and API calls from them fail with 401 if the application did use the token. Rollback: revert the manifest change (for a Deployment: kubectl rollout undo)."],
           route_to: null, excerpt: null,
           _keys: [$f.sakey], _ns: [$f.ns]})
    as $pod_findings

    # The subject's full grant list (--subject).
    | (if $want == null then []
       else
         [$grants[] | select(.subject.key == $want.key)] as $direct
         | (if $want.kind == "ServiceAccount" then
              [$grants[] | select(.subject.key == "Group:system:serviceaccounts" or .subject.key == "Group:system:serviceaccounts:\($want.namespace)" or .subject.key == "Group:system:authenticated")]
            else [] end) as $inh_all
         | ($inh_all | map(select(shown))) as $inh
         | [{id: "rbac.subject_permissions", severity: "info", object: $want.object,
             title: ("\($want.display) is named in \($direct | length) binding(s)"
               + (if ($inh | length) > 0 then " and inherits \($inh | length) more through its groups" else "" end)),
             evidence: ([$direct[] | "\(.path): \(rules_text)"]
               + [$inh[] | "Via \(.subject.display): \(.path): \(rules_text)"]
               + (if $want.kind == "ServiceAccount" then
                    [(if $samap["\($want.namespace)/\($want.name)"] == null then "The ServiceAccount does not exist." else "The ServiceAccount exists." end)]
                    + (if $have_pods then [(($sa_pods[$want.key] // []) | if length == 0 then "No running pod uses it." else "Running pods using it: \(sort | .[0:5] | join(", "))" end)] else [] end)
                  else [] end)
               + (if (($inh_all | length) - ($inh | length)) > 0 then ["\(($inh_all | length) - ($inh | length)) built-in grant(s) through system: groups are not listed (pass --include-system)."] else [] end)
               + (if $want.kind == "User" then ["Grants to the groups this user belongs to are not included: group membership comes from the authenticator."] else [] end)),
             next_steps: (if ($direct | length) == 0 then [] else ["Compare these rules with the API calls the workload or person actually makes (audit log, application code) and remove the rest."] end),
             route_to: null, excerpt: null, _keys: [$want.key], _ns: []}]
       end) as $subject_perm

    | ($subject_findings | map(. + {_keys: [._key]})) as $sf
    | ($sf + $dangling + $pod_findings) as $problems
    | ($problems | map(select($ns == "" or (._ns | has_el($ns))))) as $scoped
    | (($problems | length) - ($scoped | length)) as $out_of_scope
    | ($scoped | map(select($want == null or (._keys | has_el($want.key))))) as $selected
    | ($selected + $subject_perm)
    | map({id, severity, object, title, evidence, next_steps, route_to, excerpt})
    | sort_by((.severity | sev_rank), .object, .id) as $findings
    | {title: (if $want == null then "RBAC audit" else "RBAC audit: \($want.display)" end),
       findings: $findings,
       notes: ([
         "Audited \($clusterrolebindings[0] | items | length) ClusterRoleBinding(s), \($rolebindings[0] | items | length) RoleBinding(s), \($crs | length) ClusterRole(s), \($rls | length) Role(s), \($sas | length) ServiceAccount(s)"
           + (if $have_pods then " and \($apods | length) running pod(s)" else "" end)
           + "; \($findings | map(select(.severity != "info")) | length) problem(s) found.",
         (if $incsys then "Built-in identities and roles (system: subjects and ClusterRoles, default bindings, kubeadm:cluster-admins) are included (--include-system)."
          else "\($hidden_subj + $hidden_dangling) finding(s) about built-in identities and roles (system: subjects and ClusterRoles, default bindings, kubeadm:cluster-admins) are not shown (pass --include-system to show them)." end),
         (if $ns != "" then
            "\($out_of_scope) finding(s) outside namespace \($ns) are not shown (cluster-wide grants to users and groups, and other namespaces); run without -n for the whole cluster."
          else empty end),
         (if $have_pods then empty else "Pods were not captured, so mounted ServiceAccount tokens were not checked (see Data gaps)." end),
         ([$bindings[] | select(.agg_fallback) | .rname] | unique) as $agg
         | (if ($agg | length) > 0 then
              "Aggregated ClusterRole(s) with no rules filled in were resolved from their aggregationRule selectors: \($agg | join(", "))."
            else empty end)
       ])}
  end
