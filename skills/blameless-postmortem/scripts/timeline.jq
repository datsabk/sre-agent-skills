# timeline.jq - merge Kubernetes events, Alertmanager alerts and a change log
# into one UTC timeline for a postmortem.
# Inputs (from timeline.sh via ro_report): $events, $alerts, $changes (null when
# not given), $options ({since, until}), $now.
# Output: {title, findings, notes, gaps} (common report schema); the timeline
# itself is the last note, a Markdown table.
include "_k8s";

# Documents of a capture: collect_files gives [{path, docs}], kubectl one object.
def docs:
  if . == null then []
  elif type == "array" and length > 0 and all(.[]; type == "object" and has("path") and has("docs")) then [.[].docs[]]
  else [.]
  end;
def flat: if type == "array" then .[] else . end;

# Timestamp (ISO 8601 with Z, an offset or no zone; or epoch seconds/ms) ->
# {epoch, zone} where zone is "Z", "+02:00", "none" or "epoch"; null if unparseable.
def parse_ts:
  if type == "number" then {epoch: (if . > 100000000000 then (. / 1000 | floor) else floor end), zone: "epoch"}
  elif type != "string" then null
  else
    (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})[T ](?<t>[0-9]{2}:[0-9]{2})(?<sec>:[0-9]{2})?(?<frac>\\.[0-9]+)?(?<z>[Zz]|[+-][0-9]{2}:?[0-9]{2})?$") // null) as $c
    | if $c == null then null
      else
        (($c.sec // "") | if . == "" then ":00" else . end) as $sec
        | (($c.z // "") | if . == "z" then "Z" else . end) as $z
        | (try ("\($c.d)T\($c.t)\($sec)Z" | fromdateiso8601) catch null) as $base
        | (if $z == "" or $z == "Z" then 0
           else ($z | capture("^(?<sg>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2})$")) as $o
             | (($o.h | tonumber) * 3600 + ($o.m | tonumber) * 60) * (if $o.sg == "-" then -1 else 1 end)
           end) as $off
        | if $base == null or ($base - $off) < 86400 then null
          else {epoch: ($base - $off), zone: (if $z == "" then "none" else $z end)}
          end
      end
  end;

def iso: floor | todate;
def cell: tostring | gsub("[\r\n]+"; " ") | gsub("\\|"; "\\|");
def clip($n): if length > $n then .[0:$n] + "..." else . end;
def objref: if .ns == "" then "\(.kind | ascii_downcase)/\(.name)" else "\(.kind | ascii_downcase)/\(.ns)/\(.name)" end;

($events[0]) as $ev_cap
| ($alerts[0]) as $al_cap
| ($changes[0]) as $ch_cap
| ($options[0] // {}) as $opt
| (($opt.since // null) | parse_ts | .epoch) as $since
| (($opt.until // null) | parse_ts | .epoch) as $until
| def in_window($from; $to): ($since == null or $to >= $since) and ($until == null or $from <= $until);

# ---- Kubernetes events (core/v1 and events.k8s.io/v1 shapes) ----
  [$ev_cap | docs[] | items[] | select(type == "object")
   | (.involvedObject // .regarding // {}) as $o
   | ((.firstTimestamp // .deprecatedFirstTimestamp // .eventTime // .metadata.creationTimestamp) | parse_ts) as $f
   | select($f != null)
   | (((.lastTimestamp // .deprecatedLastTimestamp // .series.lastObservedTime // .eventTime) | parse_ts | .epoch) // $f.epoch) as $l
   | {kind: ($o.kind // "Object"), ns: ($o.namespace // ""), name: ($o.name // ""),
      reason: (.reason // ""), message: (.message // .note // ""), type: (.type // "Normal"),
      first: $f.epoch, last: ([$l, $f.epoch] | max),
      count: ([.count, .deprecatedCount, .series.count] | map(select(type == "number" and . > 0)) | max // 1)}] as $raw_events
| ($raw_events
   | group_by([.kind, .ns, .name, .reason, .message])
   | map(. as $g | $g[0] + {type: (if any($g[]; .type == "Warning") then "Warning" else $g[0].type end),
                           first: ($g | map(.first) | min), last: ($g | map(.last) | max),
                           count: ($g | map(.count) | add), objects: ($g | length)})) as $ev_groups

# ---- Alertmanager alerts (/api/v2/alerts export, or webhook payloads) ----
| [$al_cap | docs[] | flat
   | if type == "object" and (.alerts | type) == "array" then (.alerts[] | {shape: "webhook", a: .})
     elif type == "object" and (.labels | type) == "object" then {shape: "api", a: .}
     else empty end
   | .shape as $shape | .a as $a
   | ($a.startsAt | parse_ts) as $s
   | select($s != null)
   | {key: ($a.fingerprint // ($a.labels | to_entries | sort_by(.key) | tojson)), start: $s.epoch, shape: $shape,
      labels: ($a.labels // {}), summary: (($a.annotations // {}) | .summary // .message // .description // ""),
      resolved: ($shape == "webhook" and $a.status == "resolved"),
      end: (if $shape == "webhook" and $a.status == "resolved" then ($a.endsAt | parse_ts | .epoch) else null end),
      state: (if $shape == "api" then
                (if (($a.status.silencedBy // []) | length) > 0 then "silenced"
                 elif (($a.status.inhibitedBy // []) | length) > 0 then "inhibited"
                 else ($a.status.state // "active") end)
              else null end)}]
| group_by([.key, .start])
| map(. as $g | $g[0] + {resolved: any($g[]; .resolved), end: ([$g[] | .end | select(. != null)] | max), notifications: ($g | length)})
| . as $alert_list

# ---- change log (JSON lines or an array of {time, actor, action}) ----
| [$ch_cap | docs[] | flat | select(type == "object")]
| to_entries
| map(.value as $c | (($c.time // $c.timestamp) | parse_ts) as $p
      | {index: (.key + 1), raw_time: ($c.time // $c.timestamp // null), epoch: ($p.epoch // null),
         zone: ($c.time_zone // $p.zone // null),
         actor: ($c.actor // $c.user // "unknown" | tostring), action: ($c.action // $c.message // "(no action)" | tostring)})
| . as $change_list
| ($change_list | map(select(.epoch != null))) as $changes_ok

# ---- timeline rows ----
| def labels_text: to_entries | map(select(.key != "alertname" and .key != "severity")) | sort_by(.key) | map("\(.key)=\(.value)") | .[0:4] | join(" ");
  ([$ev_groups[] | select(in_window(.first; .last))
    | {epoch: .first, rank: 2, source: "k8s event", what: "\(.type) \(.reason) \(objref)",
       detail: ((.message | clip(200)) + (if .count > 1 then " (x\(.count), last \(.last | iso))" else "" end))}]
   + [$alert_list[] | . as $a
      | ({epoch: $a.start, rank: 1, source: "alert", what: "firing: \($a.labels.alertname // "unnamed")",
          detail: (([(if $a.labels.severity then "severity=\($a.labels.severity)" else empty end), ($a.labels | labels_text)] | map(select(. != "")) | join(" "))
                  + (if $a.summary != "" then ": \($a.summary | clip(160))" else "" end)
                  + (if $a.shape == "api" then " (still \($a.state) at export)" else "" end))}
         | select(in_window(.epoch; .epoch))),
        (if $a.resolved and $a.end != null then
           {epoch: $a.end, rank: 1, source: "alert", what: "resolved: \($a.labels.alertname // "unnamed")",
            detail: "after \($a.end - $a.start | human_duration)"} | select(in_window(.epoch; .epoch))
         else empty end)]
   + [$changes_ok[] | select(in_window(.epoch; .epoch))
      | {epoch, rank: 0, source: "change", what: (.action | clip(160)),
         detail: ("actor: \(.actor)" + (if .zone == "none" then " (no timezone in the source; read as UTC)" else "" end))}]
  | sort_by(.epoch, .rank, .what, .detail)) as $rows
| ($rows | length) as $n
| ([$alert_list[] | .start] | min) as $first_alert_t
| ($alert_list | map(select(.start == $first_alert_t)) | first) as $first_alert
| ([$raw_events[] | .first] | min) as $first_event_t
| ($changes_ok | map(select($first_alert_t != null and .epoch < $first_alert_t and .epoch >= $first_alert_t - 3600))) as $pre_changes
| ($change_list | map(select(.epoch != null and .zone == "none"))) as $no_zone
| {
    title: "Incident timeline",
    findings: (
      [finding("postmortem.timeline"; "info"; "timeline";
         (if $n == 0 then "Timeline: no entries in the selected window"
          else "Timeline: \($n) entries from \($rows[0].epoch | iso) to \($rows[-1].epoch | iso) (\($rows[-1].epoch - $rows[0].epoch | human_duration))" end);
         ([(if $ev_cap != null then "Kubernetes events: \($raw_events | length) objects (\($raw_events | map(.count) | add // 0) occurrences) collapsed into \($ev_groups | length) entries with count and first/last seen" else empty end),
           (if $al_cap != null then "Alerts: \($alert_list | length) firing episodes, \($alert_list | map(select(.resolved)) | length) resolved in the data, \($alert_list | map(select(.shape == "api")) | length) still active at export" else empty end),
           (if $ch_cap != null then "Changes: \($changes_ok | length) change log entries" else empty end),
           (if $since != null or $until != null then "Window: \(if $since then $since | iso else "start" end) to \(if $until then $until | iso else "end" end)" else empty end)]);
         ["Copy the table in the notes into the postmortem's Timeline section and add what the sources cannot show: who was paged and when, decisions, and communications.",
          "Keep every time in UTC; check the draft with scripts/blameless-lint.sh."];
         null)]
      + (if $ev_cap != null and $first_alert_t != null and ($first_event_t == null or $first_event_t > $first_alert_t + 600) then
           [finding("postmortem.events_may_have_expired"; "medium"; "events";
              (if $first_event_t == null then "No Kubernetes events in the capture although alerts fired; they have probably expired"
               else "Kubernetes events start \($first_event_t - $first_alert_t | human_duration) after the first alert; earlier events have probably expired" end);
              ["First alert: \($first_alert_t | iso) (\($first_alert.labels.alertname // "unnamed"))",
               (if $first_event_t != null then "Earliest Kubernetes event: \($first_event_t | iso)" else "Kubernetes events in the capture: 0" end),
               "The API server keeps events only for --event-ttl, 1h by default"];
              ["Look for the missing events in an event archive (an event exporter or log pipeline), if the cluster has one.",
               "During the next incident, capture events early: scripts/timeline.sh -n <namespace> --save-dir <dir>"];
              null)]
         else [] end)
      + (if ($pre_changes | length) > 0 then
           [finding("postmortem.change_before_alert"; "info"; "changes";
              "\($pre_changes | length) change(s) in the hour before the first alert";
              [$pre_changes[] | "\(.epoch | iso): \(.action | clip(160)) (actor: \(.actor)), \($first_alert_t - .epoch | human_duration) before \($first_alert.labels.alertname // "the first alert") fired"];
              ["Examine each change as a possible contributing factor: what it changed, how it was tested and rolled out, and why the risk was not visible. Describe the change and the process, not the person."];
              null)]
         else [] end)
      + (if ($no_zone | length) > 0 then
           [finding("postmortem.ambiguous_time"; "low"; "changes";
              (if ($no_zone | length) == 1 then "1 change log entry has no timezone; it was read as UTC" else "\($no_zone | length) change log entries have no timezone; they were read as UTC" end);
              [$no_zone[] | "Entry \(.index): time \"\(.raw_time)\" (\(.action | clip(80)))"];
              ["Add Z or a UTC offset to every change log time and rerun; a wrong assumption reorders the timeline."];
              null)]
         else [] end)
    ),
    notes: (
      (if $ev_cap != null then ["Kubernetes events expire after the API server's --event-ttl (1h by default): capture them during the incident (scripts/timeline.sh -n <namespace> --save-dir <dir>) or keep them in an event archive."]
       else ["No Kubernetes events given (--events FILE or -n NAMESPACE)."] end)
      + (if $al_cap == null then ["No Alertmanager alerts given (--alerts FILE)."] else [] end)
      + (if $ch_cap == null then ["No change log given (--changes FILE)."] else [] end)
      + (if $n > 300 then ["Showing the first 300 of \($n) entries; narrow the window with --since and --until."] else [] end)
      + [if $n == 0 then "Timeline (UTC): no entries."
         else "Timeline (UTC), oldest first:\n\n| Time (UTC) | Source | Event | Details |\n|---|---|---|---|\n"
              + ($rows[0:300] | map("| \(.epoch | iso) | \(.source) | \(.what | cell) | \(.detail | cell) |") | join("\n"))
         end]
    ),
    gaps: [$change_list[] | select(.epoch == null) | "change log entry \(.index) has no parseable time (\(.raw_time | tojson)); skipped"]
  }
