# _k8s.jq - shared jq helpers for sre-agent-skills analysis programs.
# Canonical copy: lib/_k8s.jq (synced into skills/*/scripts/ by `make sync`).
# Usage: jq -L <scripts dir> 'include "_k8s"; ...'. Compatible with jq 1.6+.

# Normalize a kubectl capture (List, single object, array or null) to an array.
def items:
  if . == null then []
  elif type == "array" then .
  elif type == "object" and has("items") then (.items // [])
  else [.]
  end;

# ISO8601 UTC timestamp (optionally with fractional seconds) -> epoch seconds.
def ts_epoch:
  if . == null or . == "" then null
  else sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601
  end;

# Seconds elapsed between the input timestamp and $now (both ISO8601).
def age($now):
  if . == null then null else (($now | ts_epoch) - ts_epoch) end;

# Seconds -> compact duration such as 42s, 3m20s, 1h2m, 1d2h.
def human_duration:
  if . == null then "n/a"
  else
    floor as $s
    | if $s < 60 then "\($s)s"
      elif $s < 3600 then "\($s / 60 | floor)m" + (if $s % 60 > 0 then "\($s % 60)s" else "" end)
      elif $s < 86400 then "\($s / 3600 | floor)h" + (if (($s % 3600) / 60 | floor) > 0 then "\(($s % 3600) / 60 | floor)m" else "" end)
      else "\($s / 86400 | floor)d" + (if (($s % 86400) / 3600 | floor) > 0 then "\(($s % 86400) / 3600 | floor)h" else "" end)
      end
  end;

# Kubernetes memory quantity -> bytes (number), or null when unparseable.
def mem_bytes:
  if . == null then null
  elif type == "number" then .
  else
    (capture("^(?<n>[0-9]+(\\.[0-9]+)?)(?<u>[A-Za-z]*)$") // null) as $c
    | if $c == null then null
      else
        ({"": 1, "m": 0.001, "k": 1000, "K": 1000, "M": 1000000, "G": 1000000000,
          "T": 1000000000000, "P": 1000000000000000,
          "Ki": 1024, "Mi": 1048576, "Gi": 1073741824, "Ti": 1099511627776,
          "Pi": 1125899906842624}[$c.u]) as $mult
        | if $mult == null then null else ($c.n | tonumber) * $mult end
      end
  end;

# Bytes -> compact binary size such as 512B, 2Ki, 256Mi, 1.5Gi.
def human_bytes:
  if . == null then "n/a"
  elif . >= 1073741824 then "\((. / 1073741824 * 10 | floor) / 10)Gi"
  elif . >= 1048576 then "\(. / 1048576 | floor)Mi"
  elif . >= 1024 then "\(. / 1024 | floor)Ki"
  else "\(. | floor)B"
  end;

# Integer percentage of $part in $whole, or null.
def pct($part; $whole):
  if $part == null or $whole == null or $whole == 0 then null
  else ($part * 100 / $whole | floor)
  end;

# For a pod: one object per container with status, joined to its spec.
def container_views:
  . as $p
  | (($p.spec.initContainers // []) | map({key: .name, value: .}) | from_entries) as $ispec
  | (($p.spec.containers // []) | map({key: .name, value: .}) | from_entries) as $cspec
  | (
      (($p.status.initContainerStatuses // [])[] | {init: true, status: ., spec: $ispec[.name]}),
      (($p.status.containerStatuses // [])[] | {init: false, status: ., spec: $cspec[.name]})
    )
  | . + {pod: $p.metadata.name, namespace: $p.metadata.namespace, name: .status.name};

def pod_ref: "pod/\(.metadata.namespace)/\(.metadata.name)";

# Controlling workload of a pod: {kind, name}. A ReplicaSet owner whose name
# ends with the pod-template-hash maps to its Deployment. Null when unmanaged.
def owner_workload:
  ((.metadata.ownerReferences // []) | map(select(.controller != false)) | first // null) as $o
  | (.metadata.labels["pod-template-hash"] // null) as $hash
  | if $o == null then null
    elif $o.kind == "ReplicaSet" and $hash != null and ($o.name | endswith("-" + $hash))
    then {kind: "Deployment", name: ($o.name | .[0:(length - ($hash | length) - 1)])}
    else {kind: $o.kind, name: $o.name}
    end;

# Select events (core/v1 Event objects) about one object.
def events_for($kind; $ns; $name):
  select(.involvedObject.kind == $kind and .involvedObject.name == $name
         and ((.involvedObject.namespace // "") == ($ns // "")));

def event_time: (.lastTimestamp // .eventTime // .firstTimestamp // .metadata.creationTimestamp);
def event_count: (.count // .series.count // 1);

# Last $n non-blank lines of a string (null-safe).
def last_lines($n):
  if . == null then null
  else split("\n") | map(select(test("\\S"))) | if length == 0 then null else .[-$n:] | join("\n") end
  end;

# Construct a finding (common report schema).
def finding($id; $severity; $object; $title; $evidence; $next; $route):
  {id: $id, severity: $severity, object: $object, title: $title,
   evidence: $evidence, next_steps: $next, route_to: $route, excerpt: null};
