# cardinality.jq - analysis module for cardinality-audit.sh (jq 1.6+).
# The shell script includes it for live sampling decisions; cardinality-report.jq
# calls `report($now)` on an object holding every capture.
include "_k8s";

# ------------------------------------------------------------ thresholds ----
def t_metric_high: 100000;      # series of one metric: high on its own
def t_metric_medium: 20000;     # series of one metric: medium on its own
def t_label_strong: 100;        # values of an ID-shaped label worth flagging
def t_label_numeric: 1000;      # values of a numeric-ID label worth flagging
def t_label_many: 10000;        # values of any label worth flagging
def t_names_many: 20000;        # distinct metric names
def t_job_samples: 10000;       # samples per scrape before a dominant job matters

# --------------------------------------------------------------- parsing ----
def num:
  if type == "number" then .
  elif type == "string" and test("^[-+]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][-+]?[0-9]+)?$") then tonumber
  else null
  end;

# Prometheus API envelope -> data (null on error or a missing capture).
def prom_data: if type == "object" and .status == "success" then .data else null end;
def vector: (prom_data // {}) | if type == "object" and .resultType == "vector" then (.result // []) else [] end;
def sample_value: (.value // [])[1] | num;

def semver:
  (capture("^v?(?<a>[0-9]+)\\.(?<b>[0-9]+)") // null)
  | if . == null then null else [(.a | tonumber), (.b | tonumber)] end;
def version_at_least($a; $b):
  semver as $v | $v != null and ($v[0] > $a or ($v[0] == $a and $v[1] >= $b));

# Input: the buildinfo capture. True for Prometheus >= 2.51, where the series
# and label-values APIs honor `limit`. Other backends report other versions.
def limit_supported:
  (prom_data // {}) as $d
  | (($d.application // "") == "") and (($d.version // "") | version_at_least(2; 51));

# ISO8601 with optional fraction and offset -> epoch seconds, or null.
def iso_epoch:
  if type != "string" then null
  else
    (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$") // null) as $c
    | if $c == null then null
      else ($c.d + "Z" | fromdateiso8601)
        - (if $c.z == "Z" then 0
           else (($c.z[1:3] | tonumber) * 3600 + ($c.z[4:6] | tonumber) * 60) * (if $c.z[0:1] == "-" then -1 else 1 end)
           end)
      end
  end;

def tohex:
  if . == 0 then "0"
  else [recurse(if . >= 16 then (. / 16 | floor) else empty end) | . % 16] | reverse | map("0123456789abcdef"[.:(. + 1)]) | join("")
  end;
def re_escape: gsub("(?<c>[\\\\.^$|?*+()\\[\\]{}])"; "\\\(.c)");

# ----------------------------------------------------------- label names ----
def legacy_label: test("^[a-zA-Z_][a-zA-Z0-9_]*$");
# /api/v1/label/<name>/values path segment: legacy names as-is, other UTF-8
# names with the U__ "values escaping" from the Prometheus API docs.
def label_path_name:
  if legacy_label then .
  else "U__" + (explode | map(
      if (. >= 48 and . <= 57) or (. >= 65 and . <= 90) or (. >= 97 and . <= 122) or . == 58 then [.] | implode
      elif . == 95 then "__"
      else "_" + tohex + "_"
      end) | join(""))
  end;
# Label name inside a PromQL selector: legacy names bare, others quoted.
def selector_label: if legacy_label then . else tojson end;

# Labels that identify a target or are structural; expected to vary.
def identity_labels:
  ["__name__", "instance", "pod", "pod_name", "kubernetes_pod_name", "node", "nodename", "kubernetes_node",
   "host", "hostname", "job", "namespace", "kubernetes_namespace", "container", "container_name",
   "endpoint", "service", "le", "quantile"];
# Labels whose values change when pods, containers or runs are replaced.
def churn_prone_labels:
  ["pod", "pod_name", "kubernetes_pod_name", "instance", "container_id", "id", "uid", "pod_uid",
   "image_id", "job_id", "run_id", "build_id", "task_id", "execution_id"];

# ------------------------------------------------------------ TSDB stats ----
def tsdb_stats: [(. // [])[] | {name: (.name // ""), value: ((.value | num) // 0)}];

# Input: the tsdb capture. Normalizes Prometheus (headStats) and
# VictoriaMetrics (totalSeries) responses; null when unavailable.
def tsdb_view:
  prom_data as $d
  | if ($d | type) != "object" then null
    else
      ($d | has("headStats")) as $prom
      | {backend: (if $prom then "prometheus" elif ($d | has("totalSeries")) then "victoriametrics" else "unknown" end),
       head_series: ((if $prom then $d.headStats.numSeries else $d.totalSeries end) | num),
       label_pairs: ((if $prom then $d.headStats.numLabelPairs else $d.totalLabelValuePairs end) | num),
       metrics: ($d.seriesCountByMetricName | tsdb_stats),
       label_values: ($d.labelValueCountByLabelName | tsdb_stats),
       label_memory: ($d.memoryInBytesByLabelName | tsdb_stats),
       pairs: ($d.seriesCountByLabelValuePair | tsdb_stats)}
    end;

# Live sampling decisions (input: the tsdb capture).
def sample_label_candidates($ok):
  [(tsdb_view // {label_values: []}).label_values[]
   | select(.value >= t_label_strong and (.name as $n | identity_labels | index($n) | not))
   | select($ok == "yes" or .value <= 2000)
   | .name] | .[0:15][];
def sample_metric_candidates:
  [(tsdb_view // {metrics: []}).metrics[] | select(.value >= 1000) | .name] | .[0:5][];
def bucket_bases:
  [(tsdb_view // {metrics: []}).metrics[] | .name | select(endswith("_bucket")) | .[0:(length - 7)]] | .[0:10];
def bucket_count_selector:
  bucket_bases | if length == 0 then empty else "{__name__=~\(map(re_escape + "_count") | join("|") | tojson)}" end;
# Input: the focus_labels capture; $count: the focus_count capture.
def focus_label_candidates($ok; $count):
  (($count | vector | first | sample_value) // null) as $c
  | if $ok != "yes" and $c != null and $c > 50000 then empty
    else [(prom_data // [])[] | select(. != "__name__")] | .[0:30][]
    end;

# ----------------------------------------------------------- value shapes ----
def shape_of:
  if test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$") then "uuid"
  elif test("^[^@[:space:]]+@[^@[:space:]]+\\.[A-Za-z]{2,}$") then "email"
  elif test("^[a-zA-Z][a-zA-Z0-9+.-]*://") then "url"
  elif test("^/") and test("/([0-9]{2,}|[0-9a-fA-F]{8,}|[0-9a-fA-F]{8}-[0-9a-fA-F-]{27})(/|\\?|$)") then "url_path_with_id"
  elif test("^[0-9]{1,3}(\\.[0-9]{1,3}){3}(:[0-9]+)?$") or test("^\\[?([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\\]?(:[0-9]+)?$") then "ip"
  elif test("^[0-9]{4}-[0-9]{2}-[0-9]{2}([T ][0-9]{2}:[0-9]{2}.*)?$") or test("^1[0-9]{9}([0-9]{3})?(\\.[0-9]+)?$") then "timestamp"
  elif test("^(0x)?[0-9a-fA-F]{16,}$") then "hex"
  elif test("^[0-9]+$") then "numeric"
  elif length > 100 then "long_text"
  else "other"
  end;
def strong_shapes: ["uuid", "hex", "email", "ip", "url", "url_path_with_id", "timestamp", "long_text"];
def shape_desc:
  {"uuid": "UUIDs", "hex": "long hex IDs", "email": "email addresses", "ip": "IP addresses", "url": "full URLs",
   "url_path_with_id": "URL paths with IDs", "timestamp": "timestamps", "numeric": "numeric IDs",
   "long_text": "free text longer than 100 characters"}[.] // "no recognizable ID shape";
# Input: array of label values -> dominant shape {shape, n, total, pct}.
def shape_summary:
  if length == 0 then null
  else (map(shape_of) | group_by(.) | map({shape: .[0], n: length}) | max_by(.n)) as $top
    | {shape: $top.shape, n: $top.n, total: length, pct: pct($top.n; length)}
  end;
# A value as evidence: mask the local part of emails, drop query strings, truncate.
def example_value:
  (if test("^[^@[:space:]]+@") then sub("^(?<a>[^@])[^@]*@"; "\(.a)***@") else . end)
  | sub("\\?.*$"; "?...")
  | if length > 60 then .[0:57] + "..." else . end;
def examples: map(select(type == "string")) | .[0:3] | map("`\(example_value)`") | join(", ");

# --------------------------------------------------------- blast radius ----
def word_re($w): "(^|[^A-Za-z0-9_:])" + ($w | re_escape) + "($|[^A-Za-z0-9_:])";
# Input: the rules capture -> flat list of loaded rules, or null.
def rule_list:
  prom_data as $d
  | if ($d | type) != "object" then null
    else [($d.groups // [])[] as $g | ($g.rules // [])[]
          | {group: ($g.name // ""), type: (if .type == "alerting" then "alert" else "record" end), name: (.name // ""),
             text: (((.query // "") | tostring) + " " + ([(.annotations // {})[] | tostring] | join(" ")))}]
    end;
def rules_using($rules; $w):
  if $rules == null then null else [$rules[] | select(.text | test(word_re($w)))] end;
def rules_text($rules; $w):
  rules_using($rules; $w) as $u
  | if $u == null then "the loaded rules could not be read (GET /api/v1/rules failed), so check rule files by hand"
    elif ($u | length) == 0 then "no loaded alerting or recording rule mentions `\($w)`"
    else "\($u | length) loaded rule(s) mention `\($w)`: "
      + ($u[0:5] | map("\(.type) `\(.name)` (group \(.group))") | join(", "))
      + (if ($u | length) > 5 then ", and \(($u | length) - 5) more" else "" end)
    end;
def jobs_text($jobs):
  if ($jobs | length) == 0 then "the scrape job that exposes it"
  else "scrape job " + ($jobs | map("`\(.)`") | join(", "))
  end;
def no_dashboards: "dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too";
def rollback_relabel: "Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.";

# Input: a series list (/api/v1/series data) -> {metrics, jobs, labels}.
def series_context:
  (if type == "array" then . else [] end) as $s
  | {metrics: ([$s[] | .["__name__"] // empty] | unique),
     jobs: ([$s[] | .job // empty] | unique),
     labels: ([$s[] | keys[]] | unique | map(select(. != "__name__")))};

# ---------------------------------------------------------------- report ----
# Input: {options, tsdb, buildinfo, runtimeinfo, churn, scrape_jobs, scrape_max,
# scrape_total, churn_jobs, histogram_counts, rules, label_values, label_series,
# metric_series, focus_count, focus_labels, focus_series, focus_values}.
def report($now):
  . as $in
  | ($in.options // {}) as $opt
  | ($in.tsdb | tsdb_view) as $t
  | ($in.buildinfo | prom_data // {}) as $bi
  | ($in.runtimeinfo | prom_data // {}) as $ri
  | ($in.rules | rule_list) as $rules
  | ($in.buildinfo | limit_supported) as $limit_ok
  | (if ($bi.application // "") != "" then "\($bi.application) \($bi.version // "")"
     elif $t != null and $t.backend == "victoriametrics" then "VictoriaMetrics (reports Prometheus API version \($bi.version // "n/a"))"
     elif (($bi.version // "") | test("^v?0\\.")) then "Thanos \($bi.version)"
     elif $bi.version then "Prometheus \($bi.version)"
     else "unknown (buildinfo unavailable)"
     end) as $server
  | (($ri.startTime | iso_epoch) as $st
     | (($ri.serverTime | iso_epoch) // ($now | iso_epoch)) as $sv
     | if $st == null or $sv == null then null else ($sv - $st) end) as $uptime
  | ($t.head_series // null) as $head
  # scrape volume per job
  | ([$in.scrape_jobs | vector[] | {job: (.metric.job // "(no job label)"), samples: ((sample_value // 0) | floor)}] | sort_by(-.samples)) as $jobs
  | ([$in.scrape_max | vector[] | {key: (.metric.job // "(no job label)"), value: ((sample_value // 0) | floor)}] | from_entries) as $jobmax
  | (($in.scrape_total | vector | first | sample_value) // null) as $scrape_total
  | ([$in.churn_jobs | vector[] | {job: (.metric.job // "(no job label)"), added: ((sample_value // 0) | floor)}] | sort_by(-.added)) as $churnjobs
  | ([$in.churn | vector[] | sample_value | select(. != null)] | max) as $rate
  | ($in.label_values // {}) as $lv
  | ($in.label_series // {}) as $ls
  | ($in.metric_series // {}) as $ms
  # ---------------------------------------------------------- labels
  | ([($t.label_values // [])[]
      | . as $l
      | select((identity_labels | index($l.name)) == null)
      | ((($lv[$l.name] // null) | prom_data) // null) as $sample
      | (($t.label_memory // []) | map(select(.name == $l.name)) | first // null) as $mem
      | {name: $l.name, count: $l.value, sample: $sample,
         shape: (if $sample == null then null else ($sample | map(select(type == "string")) | shape_summary) end),
         mem: ($mem.value // null),
         ctx: ((($ls[$l.name] // null) | prom_data) | series_context)}
      | .avg_len = (if .mem != null and .count > 0 then (.mem / .count | floor) else null end)
      | .kind = (
          if .shape != null and .shape.pct >= 50 and (.shape.shape as $s | strong_shapes | index($s)) != null and .count >= t_label_strong then "unbounded"
          elif .shape != null and .shape.pct >= 50 and .shape.shape == "numeric" and .count >= t_label_numeric then "unbounded"
          elif .count >= t_label_many then "many"
          elif .avg_len != null and .avg_len >= 64 and .mem >= 1048576 then "long"
          else null
          end)
      | select(.kind != null)]) as $flagged_labels
  | ($flagged_labels | map(.name)) as $flagged_names
  # ---------------------------------------------------------- findings
  | [
      # TSDB status unavailable (Thanos Query < 0.40, Mimir, others)
      (if $t == null then
         (if ($bi.application // "") | test("mimir"; "i") then "mimir"
          elif ($bi.version // "") | test("^v?0\\.") then "thanos"
          else "unknown" end) as $kind
         | finding("cardinality.tsdb_status_unavailable"; "medium"; "endpoint/api/v1/status/tsdb";
             "Cardinality statistics are unavailable: GET /api/v1/status/tsdb failed";
             ["Server: \($server)",
              "Without /api/v1/status/tsdb there are no series counts by metric or label; only the query-based checks ran (see Data gaps for the HTTP error)."]
             + (if $kind == "mimir" then ["Grafana Mimir does not serve /api/v1/status/tsdb; it has its own cardinality API."]
                elif $kind == "thanos" then ["Thanos Query serves /api/v1/status/tsdb from v0.40.0 and Thanos Receive from v0.27.0; older components return 404."]
                else [] end);
             (if $kind == "mimir" then
                ["Grafana Mimir: GET <prefix>/api/v1/cardinality/label_names?limit=20 and GET <prefix>/api/v1/cardinality/label_values?label_names[]=<label>&limit=20 (they need -querier.cardinality-analysis-enabled and the tenant header your gateway adds); GET <prefix>/api/v1/cardinality/active_series?selector=<selector> lists active series."]
              elif $kind == "thanos" then
                ["Thanos: run this script against Thanos Query v0.40.0 or later, against Thanos Receive (/api/v1/status/tsdb, THANOS-TENANT header per tenant), or directly against each Prometheus behind a sidecar."]
              else
                ["Thanos Query v0.40.0+ and Thanos Receive serve /api/v1/status/tsdb; run the script there or against each Prometheus directly.",
                 "Grafana Mimir: use <prefix>/api/v1/cardinality/label_names and /label_values (needs -querier.cardinality-analysis-enabled).",
                 "VictoriaMetrics serves /api/v1/status/tsdb (with topN, date, focusLabel and match[] arguments); check the URL path, for example /select/<tenant>/prometheus for cluster vmselect."]
              end)
             + ["Read-only fallback on any Prometheus-compatible API: topk(20, count by (__name__) ({__name__=~\".+\"})) is accurate but expensive; run it off-peak."];
             null)
       else empty end),

      # Many distinct metric names
      ((($t.label_values // []) | map(select(.name == "__name__")) | first // null) as $names
       | if $names != null and $names.value >= t_names_many then
           finding("cardinality.many_metric_names"; "medium"; "label/__name__";
             "\($names.value) distinct metric names: names may embed IDs, or exporters expose everything";
             ["`__name__` has \($names.value) distinct values in the head block."]
             + (if $head != null then ["Head series: \($head)."] else [] end);
             ["Look for names that embed IDs or hosts: the top of seriesCountByMetricName in /api/v1/status/tsdb?limit=200.",
              "Proposed (HUMAN-RUN): in the offending scrape job, drop families nobody uses with `metric_relabel_configs: [{source_labels: [__name__], regex: '<prefix>_.*', action: drop}]`. Blast radius: every rule and dashboard that reads those metrics; \(no_dashboards). \(rollback_relabel)"];
             null)
         else empty end),

      # Metrics with the most series
      (($t.metrics // []) | map(.name)) as $mnames
      | (($t.metrics // [])[] as $m
       | select(($m.name | test("_(count|sum)$")) and (($mnames | index($m.name | sub("_(count|sum)$"; "_bucket"))) != null) | not)
       | pct($m.value; $head) as $share
       | (($ms[$m.name] // null) | prom_data | series_context) as $ctx
       | ($ctx.labels | map(select(. as $x | $flagged_names | index($x)))) as $hot
       | (if $m.value >= t_metric_high or (($share // 0) >= 25 and $m.value >= 10000) then "high"
          elif $m.value >= t_metric_medium or (($share // 0) >= 10 and $m.value >= 5000) then "medium"
          else null end) as $sev
       | if ($m.name | endswith("_bucket")) then
           ($m.name[0:($m.name | length) - 7]) as $base
           | (($in.histogram_counts | vector | map(select(.metric.__name__ == ($base + "_count"))) | first | sample_value) // null) as $combos
           | (if $combos != null and $combos > 0 then ($m.value / $combos + 0.5 | floor) else null end) as $buckets
           | ($sev // (if $buckets != null and $buckets >= 30 and $m.value >= 5000 then "medium" else null end)) as $hsev
           | select($hsev != null)
           | finding("cardinality.histogram_bucket_explosion"; $hsev; "metric/\($m.name)";
               "Histogram `\($base)` has \($m.value) bucket series" + (if $share != null then " (\($share)% of head series)" else "" end);
               ["`\($m.name)`: \($m.value) series" + (if $share != null then " of \($head) in the head (\($share)%)" else "" end) + "."]
               + (if $buckets != null then ["About \($buckets) buckets (`le` values) x \($combos | floor) label combinations (from \($combos | floor) `\($base)_count` series)."]
                  else ["Bucket count per histogram unknown: no `\($base)_count` series count was captured."] end)
               + (if ($ctx.jobs | length) > 0 then ["Exposed by job(s): \($ctx.jobs | join(", ")) (from a sample of \(($ms[$m.name] | prom_data // []) | length) series)."] else [] end)
               + (if ($hot | length) > 0 then ["Labels on this histogram that are themselves flagged: \($hot | join(", "))."]
                  elif ($ctx.labels | length) > 0 then ["Labels on the sampled series: \($ctx.labels | join(", "))."] else [] end);
               ["Count the buckets: count(count by (le) ({__name__=\"\($m.name)\"})); find the heaviest jobs: topk(10, count by (job) ({__name__=\"\($m.name)\"})).",
                "Proposed (HUMAN-RUN): remove high-cardinality labels from the histogram at the source, or in \(jobs_text($ctx.jobs)) drop them for this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: '\($m.name)', target_label: <label>, replacement: '', action: replace}]`. Blast radius: series that differed only by that label collide and Prometheus keeps one of them, so aggregate first or drop the whole series; \(rules_text($rules; $m.name)); \(no_dashboards). \(rollback_relabel)",
                "Proposed (HUMAN-RUN): fewer buckets: drop unneeded boundaries with `{source_labels: [__name__, le], regex: '\($m.name);(<le1>|<le2>)', action: drop}` (keep `+Inf`), or store the histogram natively: `convert_classic_histograms_to_nhcb: true` (Prometheus 3) or native histograms with `scrape_native_histograms: true` (stable since 3.8). Blast radius: quantiles get coarser (dropped buckets), or queries on `\($m.name)` stop matching and must use `histogram_quantile(0.9, rate(\($base)[5m]))` (native). Rollback: revert the scrape config and reload.",
                "Proposed (HUMAN-RUN): if dashboards only need per-job latency, record `job:\($m.name):rate5m` = `sum by (job, le) (rate(\($m.name)[5m]))` and query that; this cuts query cost, not ingestion. Blast radius: one new series per job and bucket. Rollback: delete the rule and reload."];
               null)
         else
           select($sev != null)
           | finding("cardinality.high_series_metric"; $sev; "metric/\($m.name)";
               "`\($m.name)` has \($m.value) series" + (if $share != null then " (\($share)% of head series)" else "" end);
               ["`\($m.name)`: \($m.value) series" + (if $share != null then " of \($head) in the head (\($share)%)" else "" end) + "."]
               + (if ($ctx.jobs | length) > 0 then ["Exposed by job(s): \($ctx.jobs | join(", ")) (from a sample of \(($ms[$m.name] | prom_data // []) | length) series)."] else [] end)
               + (if ($hot | length) > 0 then ["Labels on this metric that are themselves flagged: \($hot | join(", "))."]
                  elif ($ctx.labels | length) > 0 then ["Labels on the sampled series: \($ctx.labels | join(", "))."] else [] end);
               ["Break it down by label: re-run this script with --metric \($m.name); heaviest jobs: topk(10, count by (job) ({__name__=\"\($m.name)\"})).",
                (if ($hot | length) > 0 then
                   "Proposed (HUMAN-RUN): in \(jobs_text($ctx.jobs)), remove `\($hot[0])` from this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: '\($m.name)', target_label: \($hot[0]), replacement: '', action: replace}]` (better: stop emitting it in the instrumentation). Blast radius: series that differed only by `\($hot[0])` collide and Prometheus keeps one of them; \(rules_text($rules; $hot[0])); \(no_dashboards). \(rollback_relabel)"
                 else
                   "Proposed (HUMAN-RUN): if nothing needs it, drop the metric in \(jobs_text($ctx.jobs)): `metric_relabel_configs: [{source_labels: [__name__], regex: '\($m.name)', action: drop}]`. Blast radius: \(rules_text($rules; $m.name)); \(no_dashboards). \(rollback_relabel)"
                 end),
                "Proposed (HUMAN-RUN): if dashboards only need an aggregate, record it (`job:\($m.name | sub("_total$"; "")):\(if ($m.name | endswith("_total")) then "rate5m" else "sum" end)` = `sum by (job) (\(if ($m.name | endswith("_total")) then "rate(\($m.name)[5m])" else $m.name end))`) and query that; this cuts query cost, not ingestion. Blast radius: one new series per job. Rollback: delete the rule and reload."];
               null)
         end),

      # Labels with many values or ID-shaped values
      ($flagged_labels[] as $l
       | ($l.ctx.jobs) as $jobs
       | (if $l.kind == "unbounded" then
            (if $l.shape.shape == "numeric" then (if $l.count >= t_label_many then "high" else "medium" end)
             else (if $l.count >= 1000 then "high" else "medium" end) end)
          else "medium" end) as $sev
       | finding(
           (if $l.kind == "unbounded" then "cardinality.unbounded_label_values" elif $l.kind == "many" then "cardinality.high_value_count_label" else "cardinality.long_label_values" end);
           $sev; "label/\($l.name)";
           (if $l.kind == "unbounded" then "Label `\($l.name)` holds \($l.shape.shape | shape_desc) (\($l.count) values): an unbounded identifier"
            elif $l.kind == "many" then "Label `\($l.name)` has \($l.count) distinct values"
            else "Label `\($l.name)` has long values (\($l.avg_len) bytes on average)" end);
           ["`\($l.name)` has \($l.count) distinct values in the head block."]
           + (if $l.shape != null then ["Sample of \($l.shape.total) values: \($l.shape.pct)% look like \($l.shape.shape | shape_desc), e.g. \($l.sample | examples)."]
              elif $l.sample == null then ["Values were not sampled" + (if $limit_ok then "." else " (this server may ignore `limit`, so only labels with at most 2000 values are sampled)." end)]
              else [] end)
           + (if $l.mem != null then ["Label values use \($l.mem | human_bytes) of index memory" + (if $l.avg_len != null then " (\($l.avg_len) bytes per value on average)." else "." end)] else [] end)
           + (if ($l.ctx.metrics | length) > 0 then ["Carried by: \($l.ctx.metrics[0:5] | join(", ")) (job \($jobs | join(", ")))."] else [] end);
           ["Find the metrics that carry it: topk(10, count by (__name__, job) ({\($l.name | selector_label)!=\"\"})) (touches every series with the label; run it off-peak)."]
           + (if $l.kind == "long" then
                ["Proposed (HUMAN-RUN): cap value length in \(jobs_text($jobs)) with `label_value_length_limit: 512` after removing the long label. Blast radius: a target with any longer value fails its whole scrape (`up` = 0, no samples kept). Rollback: remove the limit and reload."]
              else [] end)
           + ["Proposed (HUMAN-RUN): stop putting \(if $l.kind == "unbounded" then $l.shape.shape | shape_desc else "per-request values" end) in metric labels at the source (use logs, traces or exemplars); meanwhile drop the label in \(jobs_text($jobs)): `metric_relabel_configs: [{action: labeldrop, regex: \($l.name)}]`. Blast radius: every metric of the job loses `\($l.name)`; series that differed only by it collide and Prometheus keeps one of them, so drop or aggregate those metrics instead; \(rules_text($rules; $l.name)); \(no_dashboards). \(rollback_relabel)",
              "Proposed (HUMAN-RUN): guard the job with `label_limit` and `sample_limit` so the next explosion fails one scrape instead of the server. Blast radius: a target over a limit fails its whole scrape (`up` = 0). Rollback: remove the limits and reload."];
           null)),

      # Series churn
      (if $rate == null or $head == null or $head == 0 then empty
       else
         ($rate * 3600 | floor) as $per_hour
         | pct($per_hour; $head) as $ratio
         | (if $scrape_total != null and $scrape_total < $head then pct($head - $scrape_total; $head) else null end) as $stale
         | ($uptime != null and $uptime < 3600) as $fresh
         | if $ratio < 10 then empty
           elif $fresh and $stale != null and $stale < 20 then empty
           else
             ([($t.pairs // [])[] | (.name | split("=")) as $kv | select(($kv | length) >= 2)
               | {label: $kv[0], pair: .name, value} | select(.label as $x | ["__name__", "job", "le", "quantile"] | index($x) | not)]
              | group_by(.label) | map(select(length >= 2)) | sort_by(-(map(.value) | add)) | .[0:2]) as $split
             | ([($t.label_values // [])[] | select(.name as $n | churn_prone_labels | index($n)) | select(.value >= 100)]) as $prone
             | finding("cardinality.high_churn"; (if $ratio >= 25 and ($fresh | not) then "high" elif $ratio >= 25 and $stale != null and $stale >= 30 then "high" else "medium" end);
                 "server/head";
                 "High series churn: \($per_hour) new series per hour against \($head) head series";
                 ["rate(prometheus_tsdb_head_series_created_total[1h]) = \($rate | floor)/s, about \($per_hour) series per hour (\($ratio)% of the \($head) head series)."]
                 + (if $stale != null then ["Targets expose \($scrape_total | floor) samples per scrape, so about \($stale)% of head series are no longer scraped (churned or stale; they stay in memory until head compaction)."] else [] end)
                 + (if $fresh then ["Prometheus has been up for \($uptime | human_duration); the 1h rate includes series created at startup."] else [] end)
                 + (if ($churnjobs | length) > 0 then ["New series in the last hour by job: " + ($churnjobs[0:3] | map("\(.job) \(.added)") | join(", ")) + "."] else [] end)
                 + ($split | map("Head series split across values of `\(.[0].label)`: " + (.[0:3] | map("\(.pair) (\(.value))") | join(", ")) + "."))
                 + (if ($prone | length) > 0 then ["Labels that change when pods or runs are replaced: " + ($prone[0:4] | map("\(.name) (\(.value) values)") | join(", ")) + "."] else [] end);
                 ["Confirm which job churns: topk(10, sum by (job) (sum_over_time(scrape_series_added[1h]))); compare rate(prometheus_tsdb_head_series_created_total[5m]) with rate(prometheus_tsdb_head_series_removed_total[5m]) over a day.",
                  "Short-lived pods, batch runs and frequent rollouts each create a fresh set of series; per-run identifiers (run or build IDs, pod UIDs, container IDs) do the same on every restart.",
                  "Proposed (HUMAN-RUN): in \(jobs_text($churnjobs[0:1] | map(.job))), drop per-instance identifiers that no query needs, e.g. `metric_relabel_configs: [{action: labeldrop, regex: '\(if ($split | length) > 0 then $split[0][0].label else "container_id|image_id|pod_uid" end)'}]`. Blast radius: series that differed only by those labels collide and Prometheus keeps one of them; \(rules_text($rules; (if ($split | length) > 0 then $split[0][0].label else "container_id" end))); \(no_dashboards). \(rollback_relabel)",
                  "For batch work, publish one result per job (for example via recording rules or a final summary metric) instead of a label per run."];
                 null)
           end
       end),

      # Jobs that dominate ingestion
      (if ($jobs | length) > 0 and $scrape_total != null and $scrape_total > 0 then
         ($jobs[0]) as $j
         | pct($j.samples; $scrape_total) as $share
         | select($share >= 50 and $j.samples >= t_job_samples and ($jobs | length) > 1)
         | ($jobmax[$j.job] // null) as $max
         | ([$ms | to_entries[] | select(((.value | prom_data | series_context).jobs | index($j.job)) != null) | .key]) as $jm
         | finding("cardinality.job_dominates"; (if $j.samples >= 100000 then "high" else "medium" end); "job/\($j.job)";
             "Job `\($j.job)` produces \($share)% of all scraped samples";
             ["`\($j.job)`: \($j.samples) samples per scrape after metric relabeling, \($share)% of \($scrape_total | floor) across all jobs."]
             + (if $max != null then ["Largest single target of the job exposes \($max) samples per scrape."] else [] end)
             + (if ($jobs | length) > 1 then ["Next jobs: " + ($jobs[1:4] | map("\(.job) \(.samples)") | join(", ")) + "."] else [] end)
             + (if ($jm | length) > 0 then ["Top metrics from this job: \($jm | join(", "))."] else [] end);
             ["If this Prometheus is dedicated to `\($j.job)`, this is expected; otherwise one exporter can starve the others.",
              "Per-target volume: topk(10, scrape_samples_post_metric_relabeling{job=\"\($j.job)\"}); what is new: topk(10, scrape_series_added{job=\"\($j.job)\"}).",
              "Proposed (HUMAN-RUN): set `sample_limit: \(if $max != null then (($max * 3 / 2 / 1000 | floor) + 1) * 1000 else "<limit>" end)` on scrape job `\($j.job)` (about 1.5x its largest target today). Blast radius: a target that exceeds the limit fails its whole scrape (`up` = 0, no samples kept), which also fires `up`-based alerts for the job. Rollback: remove `sample_limit` and reload.",
              "Proposed (HUMAN-RUN): drop the job's heaviest unused metrics with `metric_relabel_configs` (`action: drop` on `__name__`). Blast radius: rules and dashboards that read them; \(no_dashboards). \(rollback_relabel)"];
             null)
       elif ($jobs | length) == 0 and $t != null and $head != null and $head > 0 then
         ([($t.pairs // [])[] | select(.name | startswith("job="))] | first // null) as $p
         | select($p != null)
         | pct($p.value; $head) as $share
         | select($share >= 50 and $p.value >= t_job_samples)
         | ($p.name | ltrimstr("job=")) as $job
         | finding("cardinality.job_dominates"; (if $p.value >= 100000 then "high" else "medium" end); "job/\($job)";
             "Job `\($job)` holds \($share)% of head series";
             ["`\($p.name)` labels \($p.value) of \($head) head series (\($share)%); scrape volume per job was not available."];
             ["Per-target volume: topk(10, scrape_samples_post_metric_relabeling{job=\"\($job)\"}).",
              "Proposed (HUMAN-RUN): set `sample_limit` on scrape job `\($job)` to about 1.5x its largest target. Blast radius: a target over the limit fails its whole scrape (`up` = 0). Rollback: remove `sample_limit` and reload."];
             null)
       else empty end)
    ] as $global
  # ---------------------------------------------------------- --metric NAME
  | (if $opt.metric == null then []
     else
       ($opt.metric) as $mn
       | (($in.focus_count | vector | first | sample_value) // null) as $fc
       | ([($in.focus_labels | prom_data // [])[] | select(. != "__name__")]) as $flabels
       | ($in.focus_series | prom_data) as $fseries
       | ($in.focus_values // {}) as $fv
       | if ($fc == null or $fc == 0) and ($flabels | length) == 0 then
           [finding("cardinality.metric_not_found"; "low"; "metric/\($mn)"; "No series found for metric `\($mn)`";
              ["count({__name__=\($mn | tojson)}) returned \(if $fc == null then "no result" else "0" end) and /api/v1/labels found no labels."];
              ["Check the spelling, or list similar names: /api/v1/label/__name__/values?match[]={__name__=~\"<prefix>.*\"}."]; null)]
         else
           ([$flabels[] as $L
             | (($fv[$L] // null)) as $resp
             | ($resp | prom_data) as $vals
             | {name: $L, vals: $vals,
                n: (if $vals == null then null else ($vals | length) end),
                truncated: ((($resp.warnings // []) | map(test("truncated")) | any) or (($vals // []) | length) >= 1000),
                shape: (if $vals == null then null else ($vals | map(select(type == "string")) | shape_summary) end)}]
            | sort_by(-(.n // 0), .name)) as $rows
           | ([$rows[] | select(.name == "le") | .n] | first // null) as $le
           | ($fseries | series_context) as $fctx
           | [finding("cardinality.metric_label_breakdown"; "info"; "metric/\($mn)";
                "Label breakdown of `\($mn)`" + (if $fc != null then " (\($fc | floor) series)" else "" end);
                (if $fc != null then ["Series: \($fc | floor) (count({__name__=\($mn | tojson)}))."] else [] end)
                + ["Distinct values per label: " + ($rows | map("\(.name) \(if .n == null then "n/a" elif .truncated then "\(.n)+" else .n end)"
                    + (if .shape != null and .shape.pct >= 50 and .shape.shape != "other" and .n != null and .n >= 10 then " (\(.shape.shape | shape_desc))" else "" end)) | join(", ")) + "."]
                + (if $le != null then ["Classic histogram buckets: \($le) `le` values" + (if $fc != null and $le > 0 then " x about \(($fc / $le) | floor) label combinations." else "." end)] else [] end)
                + (if $fseries != null then ["Series sample: \($fseries | length) series from job(s) \($fctx.jobs | join(", "))."] else ["No series sample (the server may ignore `limit` on /api/v1/series)."] end);
                ["The product of the per-label value counts bounds the series count; the largest factors are where to cut."];
                null)]
           + [$rows[]
              | select(.shape != null and .shape.pct >= 50 and .n != null)
              | select(((.shape.shape as $s | strong_shapes | index($s)) != null and .n >= t_label_strong) or (.shape.shape == "numeric" and .n >= t_label_numeric))
              | select(.name as $x | ($flagged_names | index($x)) == null and (identity_labels | index($x)) == null)
              | . as $r
              | finding("cardinality.unbounded_label_values"; (if $r.n >= 1000 then "high" else "medium" end); "metric/\($mn) label/\($r.name)";
                  "Label `\($r.name)` of `\($mn)` holds \($r.shape.shape | shape_desc) (\($r.n)\(if $r.truncated then "+" else "" end) values)";
                  ["/api/v1/label/\($r.name)/values?match[]=\($mn) returned \($r.n)\(if $r.truncated then "+ (truncated)" else "" end) values; \($r.shape.pct)% look like \($r.shape.shape | shape_desc), e.g. \($r.vals | examples)."];
                  ["Proposed (HUMAN-RUN): stop emitting `\($r.name)` on `\($mn)` at the source, or in \(jobs_text($fctx.jobs)) clear it for this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: '\($mn)', target_label: \($r.name), replacement: '', action: replace}]`. Blast radius: series that differed only by `\($r.name)` collide and Prometheus keeps one of them; \(rules_text($rules; $r.name)); \(no_dashboards). \(rollback_relabel)"];
                  null)]
         end
     end) as $focus
  | ($global + $focus) as $findings
  | {
      title: "PromQL cardinality audit",
      findings: $findings,
      notes: ([
        "Server: \($server)" + (if $uptime != null then "; up \($uptime | human_duration)" else "" end) + (if ($ri.storageRetention // "") != "" then "; retention \($ri.storageRetention)" else "" end) + ".",
        (if $t != null then "Head block: \($head // "n/a") series, \($t.label_pairs // "n/a") label pairs (from /api/v1/status/tsdb, top \($opt.top // 20) per statistic)." else empty end),
        (if ($t.metrics // [] | length) > 0 then "Top metrics by series: " + ($t.metrics[0:10] | map("\(.name) \(.value)" + (pct(.value; $head) as $p | if $p != null then " (\($p)%)" else "" end)) | join(", ")) + "." else empty end),
        (if ($t.label_values // [] | length) > 0 then "Labels with the most values: " + ($t.label_values[0:10] | map("\(.name) \(.value)") | join(", ")) + "." else empty end),
        (if ($jobs | length) > 0 then "Samples per scrape by job: " + ($jobs[0:5] | map("\(.job) \(.samples)" + (pct(.samples; $scrape_total) as $p | if $p != null then " (\($p)%)" else "" end)) | join(", ")) + "." else empty end),
        (if $rate == null then "Churn unknown: rate(prometheus_tsdb_head_series_created_total[1h]) returned no data (the server does not scrape its own metrics, or is not Prometheus)." else empty end),
        (if $t != null then
           (if $limit_ok then "Label values were sampled with limit=200 and series with limit=20-30; samples show value shapes and which metrics and jobs carry a label."
            else "This server may ignore `limit` on the series and label-values APIs (not Prometheus 2.51 or later), so only labels with at most 2000 values were sampled and no series samples were taken." end)
         else empty end),
        "Every proposal is a config change for a human to review, test with `promtool check config`, and roll out; nothing was changed."
      ])
    };
