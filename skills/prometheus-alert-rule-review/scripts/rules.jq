# rules.jq - review Prometheus alerting and recording rules (jq 1.6+).
# Inputs (from rule-review.sh via ro_report): $rules ([{path, docs}]),
# $promtool (promtool results or null), $options ({scrape_interval}), $now.
# PromQL is inspected with a small tokenizer, not a full parser: see
# ../references/checks.md for what it can and cannot see.
include "_k8s";

def dur_seconds:
  if type != "string" or (test("^([0-9]+(ms|s|m|h|d|w|y))+$") | not) then null
  else [scan("([0-9]+)(ms|s|m|h|d|w|y)") | (.[0] | tonumber) * ({"ms": 0.001, "s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800, "y": 31536000}[.[1]])] | add
  end;
def human_window: if . >= 60 and (. % 60) == 0 then "\(. / 60 | floor)m" else "\(. | floor)s" end;

def agg_ops: ["sum", "min", "max", "avg", "group", "stddev", "stdvar", "count", "count_values", "bottomk", "topk", "quantile", "limitk", "limit_ratio"];
def counter_fns: ["rate", "irate", "increase", "resets"];
def counter_safe_fns: ["rate", "irate", "increase", "resets", "changes", "absent", "absent_over_time", "present_over_time", "count", "count_over_time", "group", "timestamp", "last_over_time", "count_values"];
def gauge_fns: ["delta", "idelta", "deriv", "predict_linear", "holt_winters", "double_exponential_smoothing"];
def window_fns: ["rate", "irate", "increase", "delta", "idelta", "deriv", "predict_linear", "resets"];
def is_counter_name: test("_(total|count|sum|bucket)$");
def is_gauge_name: test("(^up$|_up$|_ratio$|_percent(age)?$|_celsius$|_temperature$|_info$|_gauge$|_utili[sz]ation$|_in_?flight$|_current$|_queue_length$|_limit$|_capacity$|_replicas$|_status$|_state$)");

# --------------------------------------------------------------- tokenizer ----
def tokens:
  [scan("\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*'|`[^`]*`|#[^\\n]*|\\{(?:[^}\"']|\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*')*\\}|\\[[^\\]]*\\]|[0-9][0-9A-Za-z.]*|\\.[0-9]+|[A-Za-z_:][A-Za-z0-9_:]*|==|!=|>=|<=|=~|!~|[-+*/%^<>=,()@]")]
  | map(select(startswith("#") | not));
def ident: test("^[A-Za-z_:][A-Za-z0-9_:]*$");

# parse -> {frames, refs, ranges, ops, bad}. Frames are function calls ("fn"),
# aggregations ("agg", with by/without), parentheses ("group") and label lists.
def parse:
  tokens as $t | ($t | length) as $n
  | reduce range(0; $n) as $i (
      {stack: [], frames: [], refs: [], ranges: [], ops: [], pend: null, pend_lab: null, lab_target: null,
       pend_mode: null, pend_labels: null, last_closed: null, bad: false};
      . as $s | $t[$i] as $tok | ($t[$i + 1] // "") as $nx | ($t[$i + 2] // "") as $nx2
      | ($s.stack | length) as $depth
      | (if $depth > 0 then $s.frames[$s.stack[-1]] else null end) as $top
      | ([$s.stack[] | $s.frames[.] | select(.kind == "fn" or .kind == "agg") | .name] | last) as $fn
      | if $tok == "(" then
          (if $s.pend_lab != null then
             .frames += [{kind: "labels", mode: $s.pend_lab, target: $s.lab_target, labels: [], depth: $depth, pos: $i}]
             | .pend_lab = null
           elif $s.pend != null then
             .frames += [{kind: (if (agg_ops | index($s.pend)) != null then "agg" else "fn" end), name: $s.pend,
                          by: (if $s.pend_mode == "by" then $s.pend_labels else null end),
                          without: (if $s.pend_mode == "without" then $s.pend_labels else null end), depth: $depth, pos: $i}]
             | .pend = null | .pend_mode = null | .pend_labels = null
           else .frames += [{kind: "group", depth: $depth, pos: $i}]
           end)
          | .stack += [($s.frames | length)] | .last_closed = null
        elif $tok == ")" then
          if $depth == 0 then .bad = true
          else ($s.stack[-1]) as $id | $s.frames[$id] as $f
            | .stack = $s.stack[0:-1] | .frames[$id].end = $i
            | if $f.kind == "labels" then
                (if $f.target == "pending" then .pend_mode = $f.mode | .pend_labels = $f.labels
                 elif ($f.target | type) == "number" then
                   .frames[$f.target] |= (if $f.mode == "by" then .by = $f.labels elif $f.mode == "without" then .without = $f.labels else . end)
                 else . end)
                | .last_closed = null
              else .last_closed = (if $f.kind == "agg" then $id else null end)
              end
          end
        elif ($tok | ident) then
          (if $top != null and $top.kind == "labels" then .frames[$s.stack[-1]].labels += [$tok]
           elif $tok == "by" or $tok == "without" then
             .pend_lab = $tok | .lab_target = (if $s.pend != null then "pending" else $s.last_closed end)
           elif (["on", "ignoring", "group_left", "group_right"] | index($tok)) != null then
             .ops += [{kw: $tok, depth: $depth}] | (if $nx == "(" then .pend_lab = $tok | .lab_target = null else . end)
           elif $nx == "(" then .pend = $tok
           elif (agg_ops | index($tok)) != null and ($nx == "by" or $nx == "without") then .pend = $tok
           elif (["and", "or", "unless", "offset", "bool", "atan2"] | index($tok)) != null or ($tok | test("^(inf|nan)$"; "i")) then
             .ops += [{kw: $tok, depth: $depth}]
           else
             .refs += [{name: $tok, stack: $s.stack, depth: $depth, pos: $i,
                        range: (if ($nx | startswith("[")) then $nx elif ($nx | startswith("{")) and ($nx2 | startswith("[")) then $nx2 else null end),
                        matchers: (if ($nx | startswith("{")) then $nx else null end)}]
           end)
          | (if $tok == "by" or $tok == "without" then . else .last_closed = null end)
        elif ($tok | startswith("{")) then
          (if $i > 0 and ($t[$i - 1] | ident) and ((["by", "without", "on", "ignoring", "group_left", "group_right"] | index($t[$i - 1])) == null) then .
           else .refs += [{name: (($tok | capture("__name__\\s*=\\s*\"(?<n>[^\"]+)\"") | .n) // null), stack: $s.stack, depth: $depth, pos: $i,
                           range: (if ($nx | startswith("[")) then $nx else null end), matchers: $tok}]
           end)
          | .last_closed = null
        elif ($tok | startswith("[")) then .ranges += [{range: $tok, fn: $fn}] | .last_closed = null
        else .last_closed = null
        end)
  | .bad = (.bad or (.stack | length) > 0)
  | .frames as $F
  | .refs |= map(. + {chain: ([.stack[] | $F[.]] | reverse | map(select(.kind == "fn" or .kind == "agg")))});

# Output labels of an expression: null (unknown or all kept), {by: [...]} or {without: [...]}.
def child_of($p; $f):
  ([$p.frames[] | select(.kind != "labels" and .depth == $f.depth + 1 and .pos > $f.pos and .pos < ($f.end // 1000000))]
   + [$p.refs[] | select(.depth == $f.depth + 1 and .pos > $f.pos and .pos < ($f.end // 1000000)) | . + {kind: "ref"}])
  | sort_by(.pos) | first // null;
def labels_of($p; $e):
  if $e == null or $e.kind == "ref" then null
  elif $e.kind == "group" then labels_of($p; child_of($p; $e))
  elif $e.kind == "agg" then
    if (["topk", "bottomk", "limitk", "limit_ratio"] | index($e.name)) != null then labels_of($p; child_of($p; $e))
    elif $e.name == "count_values" then null
    elif $e.by != null then {by: $e.by}
    elif $e.without != null then {without: $e.without}
    else {by: []}
    end
  elif (["label_replace", "label_join", "absent", "absent_over_time"] | index($e.name)) != null then null
  elif (["vector", "scalar", "time"] | index($e.name)) != null then {by: []}
  elif (["histogram_quantile", "histogram_fraction"] | index($e.name)) != null then
    labels_of($p; child_of($p; $e)) | if . != null and .by != null then .by -= ["le"] else . end
  else labels_of($p; child_of($p; $e))
  end;
def output_labels($p):
  if ([$p.ops[] | select(.depth == 0 and (.kw == "or" or .kw == "group_left" or .kw == "group_right"))] | length) > 0 then null
  else labels_of($p; ([$p.frames[] | select(.depth == 0 and .kind != "labels")] + [$p.refs[] | select(.depth == 0) | . + {kind: "ref"}]) | sort_by(.pos) | first // null)
  end;

def template_labels:
  [.[] | tostring | scan("\\$labels\\.([A-Za-z_][A-Za-z0-9_]*)|\\.Labels\\.([A-Za-z_][A-Za-z0-9_]*)|index \\$labels \"([^\"]+)\"") | map(select(. != null)) | .[0]] | unique;
def short_expr: gsub("\\s+"; " ") | if length > 240 then .[0:237] + "..." else . end;
def no_for: (. == null or . == "" or ((. | tostring | dur_seconds) // 1) == 0);
def heartbeat: test("^\\s*(vector\\s*\\(\\s*1\\s*\\)|1)\\s*$");

# ----------------------------------------------------------------- inputs ----
($options[0].scrape_interval // "30s") as $scrape_s
| (($scrape_s | dur_seconds) // 30) as $scrape
| [$rules[0][] as $f | ($f.docs | to_entries[]) as $d | $d.value as $doc
   | if ($doc | type) != "object" then empty
     elif ($doc | has("groups")) then {file: $f.path, doc: $d.key, cr: null, groups: ($doc.groups // [])}
     elif $doc.kind == "PrometheusRule" then {file: $f.path, doc: $d.key, cr: "\($doc.metadata.namespace // "default")/\($doc.metadata.name // "unnamed")", groups: ($doc.spec.groups // [])}
     elif ($doc.items | type) == "array" then ($doc.items[] | select(.kind == "PrometheusRule") | {file: $f.path, doc: $d.key, cr: "\(.metadata.namespace // "default")/\(.metadata.name // "unnamed")", groups: (.spec.groups // [])})
     else empty end] as $sources
| [$sources[] as $s | ($s.groups // [])[] as $g | ($g.rules // []) | to_entries[] | .value as $r
   | {file: $s.file, cr: $s.cr, src: "\($s.file)#\($s.doc)\($s.cr // "")", group: ($g.name // "unnamed"), group_labels: ($g.labels // {}),
      kind: (if $r.alert then "alert" elif $r.record then "record" else "rule" end),
      name: ($r.alert // $r.record // "rule \(.key + 1)"), expr: (($r.expr // "") | tostring), for: $r.for,
      labels: ($r.labels // {}), annotations: ($r.annotations // {})}
   | .obj = "\(.file)\(if .cr then " PrometheusRule/\(.cr)" else "" end) group/\(.group) \(.kind)/\(.name)"
   | .p = (.expr | parse)] as $all
| ($all | map(select(.kind == "alert"))) as $alerts
| [
    # ---------------------------------------------------- per-rule expression checks
    ($all[] as $r
     | if ($r.expr | test("^\\s*$")) or $r.p.bad then
         finding("rules.invalid_expression"; "high"; $r.obj; "Expression is empty or has unbalanced brackets";
           ["expr: \($r.expr | short_expr)"]; ["Fix the expression and validate it with `promtool check rules <file>`."]; null)
       else
         # counters used without rate(), or with gauge functions
         ([$r.p.refs[] | select(.name != null and (.name | is_counter_name) and (.name | contains(":") | not))
           | (.chain | map(.name)) as $fns
           | ([$fns | to_entries[] | select(.value as $x | counter_fns | index($x)) | .key] | first) as $ci
           | ([$fns | to_entries[] | select(.value as $x | gauge_fns | index($x)) | .key] | first) as $gi
           | ([.chain | to_entries[] | select(.value.kind == "agg") | .key] | first) as $ai
           | if $gi != null and ($ci == null or $gi < $ci) then {name, why: "is passed to \($fns[$gi])(), which is meant for gauges and ignores counter resets"}
             elif $ci != null and $ai != null and $ai < $ci then {name, why: "is aggregated with \($fns[$ai])() before \($fns[$ci])() (a subquery), so counter resets of single series break the result"}
             elif $ci == null and ([$fns[] | select(. as $x | counter_safe_fns | index($x))] | length) == 0 then {name, why: "is used without rate() or increase(), so the value is a running total that resets when the process restarts"}
             else empty end]) as $bad_counters
         | (if ($bad_counters | length) > 0 then
              finding("rules.counter_without_rate"; "medium"; $r.obj; "Counter `\($bad_counters[0].name)` \($bad_counters[0].why | split(",")[0])";
                ["expr: \($r.expr | short_expr)"] + ($bad_counters | map("`\(.name)` \(.why).") | unique);
                ["Wrap each counter in rate() or increase() over at least \(4 * $scrape | human_window), then aggregate: `sum by (job) (rate(\($bad_counters[0].name)[\([4 * $scrape, 300] | max | human_window)]))`.",
                 "Proposed (HUMAN-RUN): change the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only (and anything that reads its output). Rollback: revert the rule file and reload."]; null)
            else empty end),
         # rate() family on something that does not look like a counter
         ([$r.p.refs[] | select(.name != null and (.name | is_counter_name | not) and (.name | contains(":") | not))
           | select((.chain | first | .name) as $x | counter_fns | index($x))
           | select([.chain[] | .name | select(startswith("histogram_"))] | length == 0)] | first // null) as $g
         | (if $g != null then
              finding("rules.rate_on_gauge"; (if ($g.name | is_gauge_name) then "medium" else "low" end); $r.obj;
                "\($g.chain[0].name)() is applied to `\($g.name)`, which does not look like a counter";
                ["expr: \($r.expr | short_expr)",
                 "`\($g.name)` does not end in _total, _count, _sum or _bucket" + (if ($g.name | is_gauge_name) then " and is named like a gauge." else "; if it is a counter, its exporter breaks the _total naming convention." end),
                 "rate(), irate(), increase() and resets() are only meaningful for counters; on a gauge every decrease is treated as a counter reset."];
                ["For gauges use deriv() or delta() for change, or avg_over_time()/max_over_time() for level; if `\($g.name)` is a native histogram, ignore this.",
                 "Proposed (HUMAN-RUN): change the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only. Rollback: revert the rule file and reload."]; null)
            else empty end),
         # range windows shorter than 4x the scrape interval
         ([$r.p.ranges[] | select(.fn as $x | window_fns | index($x))
           | . + {secs: (.range | ltrimstr("[") | rtrimstr("]") | split(":")[0] | dur_seconds)}
           | select(.secs != null and .secs < 4 * $scrape)] | sort_by(.secs) | first // null) as $w
         | (if $w != null then
              finding("rules.short_range_window"; (if $w.secs < 2 * $scrape then "high" else "medium" end); $r.obj;
                "\($w.fn)() uses a \($w.range) window, shorter than 4x the \($scrape_s) scrape interval";
                ["expr: \($r.expr | short_expr)",
                 "\($w.range) holds at most \(($w.secs / $scrape) | floor) samples at a \($scrape_s) scrape interval; one missed or late scrape leaves \($w.fn)() with too few points and the result disappears."];
                ["Use at least [\(4 * $scrape | human_window)] (4x the scrape interval, the same rule Grafana's $__rate_interval follows); check the real interval of the job (--scrape-interval)."
                 , "Proposed (HUMAN-RUN): widen the window in source control, run `promtool check rules`, and reload. Blast radius: this rule reacts a little slower. Rollback: revert the rule file and reload."]; null)
            else empty end),
         # histogram_quantile over classic buckets aggregated without le
         ([$r.p.refs[] | select(.name != null and (.name | endswith("_bucket"))) | .name as $bm
           | (.chain | map(.name) | to_entries | map(select(.value == "histogram_quantile" or .value == "histogram_fraction")) | first | .key) as $hq
           | select($hq != null)
           | .chain[0:$hq][] | select(.kind == "agg" and (.name as $nm | ["topk", "bottomk", "limitk", "limit_ratio"] | index($nm)) == null)
           | select((.by != null and ((.by | index("le")) == null)) or (.without != null and ((.without | index("le")) != null)) or (.by == null and .without == null))| . + {metric: $bm}] | first // null) as $agg
         | (if $agg != null then
              finding("rules.histogram_quantile_without_le"; "high"; $r.obj; "histogram_quantile() over classic buckets, but `\($agg.name)` drops the `le` label";
                ["expr: \($r.expr | short_expr)",
                 "\($agg.name)" + (if $agg.by != null then " by (\($agg.by | join(", ")))" elif $agg.without != null then " without (\($agg.without | join(", ")))" else " with no by clause" end) + " removes `le`, so histogram_quantile() gets no buckets and returns nothing."];
                ["Keep `le` in the aggregation: `\($agg.name) by (\((($agg.by // []) + ["le"]) | unique | join(", "))) (rate(\($agg.metric)[5m]))`.",
                 "Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only; it starts returning values. Rollback: revert the rule file and reload."]; null)
            else empty end),
         # catch-all regex matchers
         ([$r.p.refs[] | .matchers // empty | [match("(?<l>[A-Za-z_][A-Za-z0-9_]*|\"[^\"]*\")\\s*(?<op>=~|!~)\\s*(?<v>\"\\^?(\\.\\*)+\\$?\"|'\\^?(\\.\\*)+\\$?')"; "g")
           | {label: .captures[0].string, op: .captures[1].string, value: .captures[2].string}][]]) as $ca
         | (if ($ca | length) > 0 then
              ($ca | map(select(.op == "!~")) | length > 0) as $never
              | finding("rules.catch_all_regex"; (if $never then "high" else "low" end); $r.obj;
                  (if $never then "Matcher `\($ca | map(select(.op == "!~")) | first | "\(.label)!~\(.value)")` can never match, so the rule returns nothing"
                   else "Matcher `\($ca[0].label)=~\($ca[0].value)` matches everything and filters nothing" end);
                  ["expr: \($r.expr | short_expr)"] + ($ca | map("`\(.label)\(.op)\(.value)`") | unique);
                  [(if $never then "Remove the matcher or replace it with the selection you meant; as written the alert can never fire."
                    else "Remove the matcher (it is usually a dashboard variable left at All) or replace it with the selection you meant." end),
                   "Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only. Rollback: revert the rule file and reload."]; null)
            else empty end),
         # $labels.X after an aggregation removed X
         (if $r.kind == "alert" then
            output_labels($r.p) as $out
            | ([$r.annotations, $r.labels] | map(to_entries[] | .value) | template_labels) as $used
            | (if $out == null then []
               elif $out.by != null then [$used[] | select(. as $x | $out.by | index($x) | not)]
               else [$used[] | select(. as $x | $out.without | index($x))] end) as $missing
            | if ($missing | length) > 0 then
                finding("rules.label_removed_by_aggregation"; "medium"; $r.obj;
                  "Templates use $labels.\($missing | join(", $labels.")), but the expression's aggregation removes \(if ($missing | length) == 1 then "it" else "them" end)";
                  ["expr: \($r.expr | short_expr)",
                   "Labels left after the aggregation: " + (if $out.by != null then (if ($out.by | length) == 0 then "none" else ($out.by | join(", ")) end) else "all except \($out.without | join(", "))" end) + ".",
                   "`$labels` holds only the expression's output labels (not the rule's own `labels:`), so these render as empty strings."];
                  ["Add \($missing | map("`\(.)`") | join(", ")) to the by () clause, or stop using \(if ($missing | length) == 1 then "it" else "them" end) in the annotations.",
                   "Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: adding a by label can split one alert into several. Rollback: revert the rule file and reload."]; null)
              else empty end
          else empty end),
         # irate in alerts
         (if $r.kind == "alert" and ([$r.p.refs[].chain[] | select(.name == "irate")] | length) > 0 then
            finding("rules.irate_in_alert"; "low"; $r.obj; "Alert uses irate(), which only looks at the last two samples";
              ["expr: \($r.expr | short_expr)", "irate() reacts to single-scrape spikes, so the condition flips and resets `for:`; the Prometheus docs recommend rate() for alerts."];
              ["Use rate() over at least \(4 * $scrape | human_window).",
               "Proposed (HUMAN-RUN): change the rule in source control and reload. Blast radius: this alert becomes less jumpy. Rollback: revert and reload."]; null)
          else empty end)
       end),

    # ---------------------------------------------------- alert hygiene
    ($alerts[] as $a
     | ($a.expr | test("(^|[^A-Za-z0-9_:])up\\s*(\\{[^}]*\\})?\\s*(==\\s*0([^.0-9]|$)|<\\s*1([^.0-9]|$))")) as $up
     | if ($a.for | no_for) and ($a.expr | heartbeat | not) then
         if $up then
           finding("rules.up_without_for"; "high"; $a.obj; "`up == 0` alert without `for:` pages on a single failed scrape";
             ["expr: \($a.expr | short_expr)", "for: not set; one timed-out scrape (a deploy, a GC pause, a network blip) fires it."];
             ["Add `for: 5m` (at least a few scrape intervals); consider absent() or a staleness check for targets that disappear.",
              "Proposed (HUMAN-RUN): add `for:` in source control, run `promtool check rules`, and reload. Blast radius: the alert fires a few minutes later. Rollback: revert the rule file and reload."]; null)
         else
           finding("rules.missing_for"; "medium"; $a.obj; "Alert has no `for:`, so it fires on the first evaluation that matches";
             ["expr: \($a.expr | short_expr)", "for: not set"];
             ["Add a `for:` that covers normal blips (often 5m-15m; at least 2-3 evaluation intervals).",
              "Proposed (HUMAN-RUN): add `for:` in source control, run `promtool check rules`, and reload. Blast radius: the alert fires later. Rollback: revert the rule file and reload."]; null)
         end
       else empty end),
    ($alerts | group_by(.src + "/" + .group)[] as $g
     | ($g | map(select((.labels.severity // .group_labels.severity // "") == "")) | map(.name)) as $nosev
     | ($g | map((["summary", "description", "runbook_url"] - ((.annotations | keys) + [])) as $m | select(($m | length) > 0) | "\(.name) (\($m | join(", ")))")) as $noann
     | ($g[0] | "\(.file)\(if .cr then " PrometheusRule/\(.cr)" else "" end) group/\(.group)") as $gobj
     | (if ($nosev | length) > 0 then
          finding("rules.missing_severity"; "medium"; $gobj; "\($nosev | length) alert(s) have no `severity` label";
            ["Alerts without severity: \($nosev | join(", "))."];
            ["Add a `severity` label (for example page, ticket or info) so Alertmanager can route them; unrouted alerts land on the default receiver.",
             "Proposed (HUMAN-RUN): add the labels in source control and reload. Blast radius: routing of these alerts changes. Rollback: revert and reload."]; null)
        else empty end),
       (if ($noann | length) > 0 then
          finding("rules.missing_annotations"; "low"; $gobj; "\($noann | length) alert(s) lack summary, description or runbook_url";
            ["Missing annotations: \($noann | join("; "))."];
            ["Add `summary` (one line), `description` (what is wrong, with {{ $value }} and the labels that matter) and `runbook_url`."]; null)
        else empty end)),

    # ---------------------------------------------------- recording rule names
    ($all | map(select(.kind == "record")) | group_by(.src + "/" + .group)[] as $g
     | ($g | map(select(.name | test("^[a-zA-Z_][a-zA-Z0-9_]*:[a-zA-Z_][a-zA-Z0-9_]*(:[a-zA-Z0-9_]+)+$") | not))) as $bad
     | select(($bad | length) > 0)
     | finding("rules.recording_rule_naming"; "low"; ($g[0] | "\(.file)\(if .cr then " PrometheusRule/\(.cr)" else "" end) group/\(.group)");
         "\($bad | length) recording rule(s) do not follow level:metric:operations";
         ($bad | map(. as $b
           | output_labels($b.p) as $out
           | ([$b.p.refs[] | select(.name != null)] | first // null) as $ref
           | ([$b.p.ranges[] | select(.fn != null)] | first // null) as $rg
           | (if $out != null and $out.by != null and ($out.by | length) > 0 then ($out.by | join("_")) else "<level>" end) as $level
           | (if $ref == null then "<metric>" elif $rg != null and ((counter_fns | index($rg.fn)) != null) then ($ref.name | sub("_total$"; "")) else $ref.name end) as $metric
           | (if $rg != null then "\($rg.fn)\($rg.range | ltrimstr("[") | rtrimstr("]") | split(":")[0])" else "sum" end) as $ops
           | "`\($b.name)`: suggested `\($level):\($metric):\($ops)`"));
         ["Recording rules should be named level:metric:operations (Prometheus naming practices), for example job:http_requests:rate5m.",
          "Proposed (HUMAN-RUN): rename in source control and update every rule, dashboard and alert that reads the old name; keep the old rule until consumers have moved. Blast radius: consumers of the old name go empty after the switch. Rollback: restore the old name and reload."]; null)),

    # ---------------------------------------------------- duplicates
    ($alerts | group_by(.name)[] | select(length > 1)
     | group_by(.labels | tojson) | map(select(length > 1))[]
     | finding("rules.duplicate_alert_name"; "medium"; "alert/\(.[0].name)"; "Alert `\(.[0].name)` is defined \(length) times with the same labels";
         ["Defined in: \(map("\(.file)\(if .cr then " PrometheusRule/\(.cr)" else "" end) group/\(.group)") | join("; "))."];
         ["Same-name alerts are fine as severity tiers with different labels; identical ones fire twice or hide each other in Alertmanager. Remove one or give each a distinct severity."]; null)),
    ($sources[] | . as $s | (.groups | map(.name // "") | group_by(.) | map(select(length > 1) | .[0]))[]
     | finding("rules.duplicate_group_name"; "high"; "\($s.file)\(if $s.cr then " PrometheusRule/\($s.cr)" else "" end) group/\(.)"; "Group name `\(.)` is repeated in the same file";
         ["Prometheus refuses to load a rule file whose group names repeat."]; ["Rename or merge the groups, then run `promtool check rules`."]; null)),

    # ---------------------------------------------------- coverage across all inputs
    (if ($alerts | length) > 0 and ([$alerts[] | select(.expr | heartbeat)] | length) == 0 then
       finding("rules.no_deadman_switch"; "low"; "all inputs"; "No always-firing heartbeat alert (dead man's switch)";
         ["None of the \($alerts | length) alerts is `vector(1)`; if Prometheus, rule evaluation or Alertmanager stops, nothing notices."];
         ["If the heartbeat lives in another rule file, ignore this; otherwise add an always-firing `Watchdog` alert routed to an external dead man's switch service."]; null)
     else empty end),
    (if ($alerts | length) > 0 and ([$all[] | select(.expr | test("absent(_over_time)?\\s*\\("))] | length) == 0 then
       finding("rules.no_absent_alerts"; "low"; "all inputs"; "No alert uses absent() or absent_over_time()";
         ["When a target disappears from service discovery, its series vanish and threshold alerts on them stay silent."];
         ["Add absent() alerts for the metrics you cannot afford to lose, for example `absent(up{job=\"payments-api\"})` with `for: 10m`."]; null)
     else empty end),

    # ---------------------------------------------------- promtool
    (($promtool[0] // null) as $pt
     | if $pt == null or ($pt.available // false) == false then empty
       else ($pt.results // [])[]
         | (.output // "" | split("\n") | map(select(length > 0 and (startswith("Checking ") | not)))) as $lines
         | if (.exit_code // 0) != 0 then
             finding("rules.promtool_failed"; "high"; .target; "promtool check rules failed: Prometheus would refuse this file";
               ($lines[0:12]); ["Fix the errors promtool reports; Prometheus keeps the previous rules if a reload fails, so new rules silently never load."]; null)
           elif ($lines | map(select(test("lint error|FAILED"))) | length) > 0 then
             finding("rules.promtool_lint"; "low"; .target; "promtool reports lint problems";
               ($lines | map(select(test("SUCCESS") | not)) | .[0:12]); ["Resolve the lint findings (usually duplicate rules)."]; null)
           else empty end
       end)
  ] as $findings
| ($promtool[0] // null) as $pt
| {
    title: "Prometheus alert rule review",
    findings: $findings,
    notes: [
      "Reviewed \($all | length) rule(s) (\($alerts | length) alerting, \($all | map(select(.kind == "record")) | length) recording) in \($sources | length) rule document(s); scrape interval assumed \($scrape_s).",
      (if $pt == null then "promtool result not captured."
       elif ($pt.available // false) == false then "promtool is not installed, so syntax was not validated by promtool."
       else "promtool \($pt.version // "") check rules: " + (($pt.results // []) | map("\(.target) \(if (.exit_code // 0) == 0 then "OK" else "FAILED" end)") | join(", ")) + "." end),
      "PromQL is inspected with a lightweight tokenizer, not a full parser; see references/checks.md for its limits."
    ]
  }
