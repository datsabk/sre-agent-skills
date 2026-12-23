# otelcol-health.jq - why a running OpenTelemetry Collector drops or does not
# export data, from two scrapes of its internal metrics and (with --k8s) its
# pods and redacted logs.
# Inputs (from otelcol-health.sh via ro_report): $metrics_first and
# $metrics_second (Prometheus text as JSON strings, or null), $scrape
# ({interval_seconds, url}), $pods (pod List or null), $logs ({key: text}), $now.
# Output: {title, findings, notes} (common report schema, see _render.jq).
include "_k8s";

def sig_of: {"spans": "traces", "metric_points": "metrics", "log_records": "logs", "profile_samples": "profiles"}[.] // .;
def unit_of: {"traces": "spans", "metrics": "metric points", "logs": "log records", "profiles": "profile samples"}[.] // "items";

# Metric name without the Prometheus type/unit suffixes the exporter may add
# (_total, unit suffixes, and the doubled "__unit__total" form of some versions).
def canon_metric:
  sub("_total$"; "") | sub("__.*$"; "")
  | ({"otelcol_process_memory_rss_bytes": "otelcol_process_memory_rss",
      "otelcol_process_uptime_seconds": "otelcol_process_uptime"}[.] // .);

def unescape_label: gsub("\\\\\""; "\"") | gsub("\\\\\\\\"; "\\");

# Prometheus text exposition -> [{name (canonical), raw, labels, value}] for otelcol_* samples.
def parse_prom:
  if type != "string" then []
  else
    [ split("\n")[] | select(startswith("otelcol_"))
      | (capture("^(?<name>[a-zA-Z_:][a-zA-Z0-9_:]*)(\\{(?<labels>.*)\\})?[ \\t]+(?<value>[-+]?[0-9][0-9.eE+-]*)([ \\t]+[-0-9]+)?[ \\t]*$") // null)
      | select(. != null)
      | {name: (.name | canon_metric), raw: .name,
         labels: (if .labels == null or .labels == "" then {}
                  else [.labels | match("([a-zA-Z_][a-zA-Z0-9_]*)=\"((?:[^\"\\\\]|\\\\.)*)\""; "g")
                        | {key: .captures[0].string, value: (.captures[1].string | unescape_label)}] | from_entries
                  end),
         value: (.value | tonumber)} ]
  end;

# Sum samples whose name matches $re (named groups kind and sig) by "<label>|<signal>|<kind>".
def tally($re; $key_label):
  [ .[] | . as $s | ($s.name | capture($re) // null) as $c | select($c != null)
    | {key: "\($s.labels[$key_label] // "unknown")|\($c.sig | sig_of)|\($c.kind)", value: $s.value} ]
  | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) | from_entries;

def gauge($name; $key_label):
  [ .[] | select(.name == $name) | {key: "\(.labels[$key_label] // "unknown")|\(.labels.data_type // "")", value: .value} ]
  | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) | from_entries;

def scalar($name): [ .[] | select(.name == $name) | .value ] | if length == 0 then null else add end;

# Increase of a counter between the scrapes; a decrease means a restart (reset).
def delta($a; $b): if $b == null then 0 elif $a == null or $b < $a then $b else $b - $a end;

def dec1: (. * 10 | floor) as $i | "\($i / 10 | floor).\($i % 10)";
def rate($d; $secs):
  if $d == 0 or $secs <= 0 then "0/s"
  elif ($d / $secs) >= 10 then "\($d / $secs | floor)/s"
  elif ($d / $secs) >= 1 then "\($d / $secs | dec1)/s"
  else "\($d * 60 / $secs | floor)/min"
  end;
def int: floor;

def log_lines: if type == "string" then split("\n") | map(select(test("\\S"))) else [] end;
def clip: if length > 300 then .[0:300] + "..." else . end;
def component_of: (capture("\"otelcol\\.component\\.id\": ?\"(?<c>[^\"]+)\"") // capture("\"name\": ?\"(?<c>[^\"]+)\"") // {c: null}).c;
def error_of: ((capture("\"error\": ?\"(?<e>(?:[^\"\\\\]|\\\\.)*)\"") | {e: (.e // "")}) // {e: null}).e | if . == null then null else gsub("\\\\\""; "\"") end;

($metrics_first[0] | parse_prom) as $m1
| ($metrics_second[0] | parse_prom) as $m2
| ($metrics_first[0] != null) as $have_metrics
| ($scrape[0] // {}) as $sc
| ($pods[0] | items) as $allpods
| ($pods[0] != null) as $have_pods
| ($logs[0] // {}) as $logmap
| ($m1 | scalar("otelcol_process_uptime")) as $up1
| ($m2 | scalar("otelcol_process_uptime")) as $up2
| ($up1 != null and $up2 != null and $up2 < $up1) as $restarted
| (if $up1 != null and $up2 != null and $up2 > $up1 then ($up2 - $up1) else ($sc.interval_seconds // 30) end) as $secs
| "^otelcol_exporter_(?<kind>sent|send_failed|enqueue_failed)_(?<sig>spans|metric_points|log_records|profile_samples)$" as $exp_re
| "^otelcol_receiver_(?<kind>accepted|refused|failed)_(?<sig>spans|metric_points|log_records|profile_samples)$" as $rcv_re
| ($m1 | tally($exp_re; "exporter")) as $e1 | ($m2 | tally($exp_re; "exporter")) as $e2
| ($m1 | tally($rcv_re; "receiver")) as $r1 | ($m2 | tally($rcv_re; "receiver")) as $r2
| ([$m1, $m2] | map(
      (map(select(.name | test("^otelcol_processor_memory_limiter_refused_"))) | tally("^otelcol_processor_memory_limiter_(?<kind>refused)_(?<sig>spans|metric_points|log_records|profile_samples)$"; "processor"))
      + (map(select((.labels.processor // "") | startswith("memory_limiter"))) | tally("^otelcol_processor_(?<kind>refused)_(?<sig>spans|metric_points|log_records|profile_samples)$"; "processor")))) as [$ml1, $ml2]
| ($m1 | tally("^otelcol_scraper_(?<kind>errored)_(?<sig>metric_points)$"; "receiver")) as $s1
| ($m2 | tally("^otelcol_scraper_(?<kind>errored)_(?<sig>metric_points)$"; "receiver")) as $s2
| ($m2 | gauge("otelcol_exporter_queue_size"; "exporter")) as $qsize
| ($m1 | gauge("otelcol_exporter_queue_size"; "exporter")) as $qsize1
| ($m2 | gauge("otelcol_exporter_queue_capacity"; "exporter")) as $qcap
| ($m2 | scalar("otelcol_process_memory_rss")) as $rss
| ($m2 | scalar("otelcol_process_runtime_heap_alloc_bytes")) as $heap
| ([$e2 | keys[] | split("|") | "\(.[0])|\(.[1])"] | unique | map(split("|") | {exporter: .[0], signal: .[1]}
     | . + {sent: delta($e1["\(.exporter)|\(.signal)|sent"]; $e2["\(.exporter)|\(.signal)|sent"]),
            failed: delta($e1["\(.exporter)|\(.signal)|send_failed"]; $e2["\(.exporter)|\(.signal)|send_failed"]),
            enq: delta($e1["\(.exporter)|\(.signal)|enqueue_failed"]; $e2["\(.exporter)|\(.signal)|enqueue_failed"]),
            total_failed: ($e2["\(.exporter)|\(.signal)|send_failed"] // 0), total_enq: ($e2["\(.exporter)|\(.signal)|enqueue_failed"] // 0)})) as $exps
| ([$r2 | keys[] | split("|") | "\(.[0])|\(.[1])"] | unique | map(split("|") | {receiver: .[0], signal: .[1]}
     | . + {accepted: delta($r1["\(.receiver)|\(.signal)|accepted"]; $r2["\(.receiver)|\(.signal)|accepted"]),
            refused: delta($r1["\(.receiver)|\(.signal)|refused"]; $r2["\(.receiver)|\(.signal)|refused"]),
            failed: delta($r1["\(.receiver)|\(.signal)|failed"]; $r2["\(.receiver)|\(.signal)|failed"])})) as $rcvs
| ([$ml2 | keys[] | split("|") | {processor: .[0], signal: .[1], refused: delta($ml1["\(.[0])|\(.[1])|refused"]; $ml2["\(.[0])|\(.[1])|refused"])}] | map(select(.refused > 0))) as $mlref
| ([$s2 | keys[] | split("|") | {receiver: .[0], errored: delta($s1["\(.[0])|\(.[1])|errored"]; $s2["\(.[0])|\(.[1])|errored"])}] | map(select(.errored > 0))) as $screrr
| ($exps | map(select(.enq > 0) | .exporter) | unique) as $enq_exporters
| "the \($secs | int)s between the two scrapes" as $window
| [
    # ---------------------------------------------------------------- metrics
    (if $have_metrics and (($m1 | length) == 0 or ($m2 | length) == 0) then
       finding("otel.metrics_missing"; "high"; "metrics \($sc.url // "endpoint")"; "The endpoint returned no collector internal metrics (otelcol_*)";
         ["Samples named otelcol_* in the scrapes: first \($m1 | length), second \($m2 | length)"];
         ["Check that the URL is the collector's internal telemetry port (default 8888, path /metrics) and not an application or prometheus exporter port.", "Internal metrics are missing when service.telemetry.metrics.level is none or no pull reader is configured (run otelcol-lint.sh on the config)."]; null)
     else empty end),
    (if $restarted then
       finding("otel.collector_restarted"; "high"; "metrics \($sc.url // "endpoint")"; "The collector restarted between the two scrapes";
         ["otelcol_process_uptime went from \($up1 | int)s to \($up2 | int)s", "Counter deltas use the second scrape only, so rates are approximate"];
         ["Find out why it restarted: OOM kill, crash or rollout (rerun with --k8s for pod status and logs)."]; null)
     else empty end),
    ($exps[] | select(.enq > 0) | . as $x
     | ($qsize["\($x.exporter)|\($x.signal)"] // $qsize["\($x.exporter)|"] // null) as $qs
     | ($qcap["\($x.exporter)|\($x.signal)"] // $qcap["\($x.exporter)|"] // null) as $qc
     | finding("otel.exporter_enqueue_failed"; "critical"; "exporter/\($x.exporter) \($x.signal)"; "Exporter \($x.exporter) is dropping \($x.signal): its sending queue is full";
         ["enqueue_failed: +\($x.enq | int) \($x.signal | unit_of) in \($window) (\(rate($x.enq; $secs)))",
          "sent: +\($x.sent | int), send_failed: +\($x.failed | int) in the same window",
          (if $qs != null and $qc != null then "Queue: \($qs | int) of \($qc | int) batches (\(pct($qs; $qc) // 0)%)" else "Queue size metrics not present" end)];
         ["Data that cannot enter the queue is lost (or refused back to the sender). The queue fills because the backend is failing or too slow: fix the export errors first.",
          "Read the export error in the collector logs: kubectl logs <collector-pod> -n <namespace> --tail=200 | grep -E 'Exporting failed|queue is full' (or rerun with --k8s).",
          "Proposed (HUMAN-RUN): only after the backend is healthy, raise sending_queue.queue_size or num_consumers, or add sending_queue.storage (persistent queue) for outages. Blast radius: collector memory or disk. Rollback: restore the previous sending_queue values."]; null)),
    ($exps[] | select(.failed > 0) | . as $x
     | pct($x.failed; ($x.failed + $x.sent)) as $fp
     | finding("otel.exporter_send_failed";
         (if $x.sent == 0 then "critical" elif $fp >= 10 then "high" else "medium" end);
         "exporter/\($x.exporter) \($x.signal)";
         (if $x.sent == 0 then "Exporter \($x.exporter) delivers no \($x.signal): every send fails" else "Exporter \($x.exporter) fails to send \($fp)% of \($x.signal)" end);
         ["send_failed: +\($x.failed | int) \($x.signal | unit_of) in \($window) (\(rate($x.failed; $secs)))",
          "sent: +\($x.sent | int) (\(rate($x.sent; $secs)))", "Since start: send_failed \($x.total_failed | int), enqueue_failed \($x.total_enq | int)"];
         ["send_failed counts requests that failed after retries; the data is dropped (or rejected to the sender when there is no queue).",
          "The cause is in the exporter's error: look for \"Exporting failed\" in the collector logs (DNS, connection refused, TLS, 401/403 auth, 413 payload size, 429/503 throttling).",
          "Check the exporter endpoint and TLS settings with otelcol-lint.sh and test reachability of the backend from the collector's network."]; null)),
    ($qsize | to_entries[] | (.key | split("|")) as $k | select(($enq_exporters | index($k[0])) == null)
     | . as $q | ($qcap[$q.key] // null) as $cap
     | select($cap != null and $cap > 0)
     | pct($q.value; $cap) as $p
     | ($qsize1[$q.key] // null) as $before
     | select($p >= 50)
     | finding("otel.exporter_queue_saturated"; (if $p >= 90 then "high" else "medium" end); "exporter/\($k[0])\(if $k[1] != "" then " \($k[1])" else "" end)";
         "Sending queue of exporter \($k[0]) is \($p)% full";
         ["Queue: \($q.value | int) of \($cap | int) batches", (if $before != null then "First scrape: \($before | int) batches" else empty end)];
         ["A filling queue means the backend accepts data slower than it arrives; when it is full, data is dropped (enqueue_failed).",
          "Compare sent and send_failed for this exporter; check backend latency and throttling (429/503) in the collector logs."]; null)),
    ($rcvs[] | select(.refused > 0) | . as $x
     | finding("otel.receiver_refused"; "high"; "receiver/\($x.receiver) \($x.signal)"; "Receiver \($x.receiver) refuses \($x.signal) from its senders";
         ["refused: +\($x.refused | int) \($x.signal | unit_of) in \($window) (\(rate($x.refused; $secs)))", "accepted: +\($x.accepted | int) (\(rate($x.accepted; $secs)))"];
         ["Refused data was returned to the sender with an error; senders that do not retry lose it.",
          "Usual causes: memory_limiter refusing (see memory findings), or a full exporter queue propagating back (enqueue_failed)."]; null)),
    ($rcvs[] | select(.failed > 0) | . as $x
     | finding("otel.receiver_failed"; "medium"; "receiver/\($x.receiver) \($x.signal)"; "Receiver \($x.receiver) failed to process \($x.signal) because of internal errors";
         ["failed: +\($x.failed | int) \($x.signal | unit_of) in \($window)"];
         ["Read the collector logs around the receiver for the error."]; null)),
    ($mlref[] | . as $x
     | finding("otel.memory_limiter_refusing"; "high"; "processor/\($x.processor) \($x.signal)"; "memory_limiter is refusing \($x.signal): the collector is above its memory soft limit";
         ["refused: +\($x.refused | int) \($x.signal | unit_of) in \($window) (\(rate($x.refused; $secs)))", (if $rss != null then "Process RSS: \($rss | human_bytes)" else empty end), (if $heap != null then "Go heap in use: \($heap | human_bytes)" else empty end)];
         ["The collector protects itself; receivers return errors and senders must retry. Find what holds memory: a growing sending queue (backend down), large batches, or more traffic than one instance can handle.",
          "Proposed (HUMAN-RUN): scale out the collector or raise its memory limit together with memory_limiter limit_percentage. Blast radius: collector pod resources. Rollback: restore the previous replicas or limits."]; null)),
    ($screrr[] | . as $x
     | finding("otel.scraper_errors"; "medium"; "receiver/\($x.receiver)"; "Scraping receiver \($x.receiver) fails to scrape some metrics";
         ["errored metric points: +\($x.errored | int) in \($window)"];
         ["Read the collector logs for the scrape error (target down, credentials, permissions)."]; null)),
    (if $have_metrics and ($m2 | length) > 0 and ($restarted | not) and ([$rcvs[] | .accepted + .refused + .failed] | add // 0) == 0 then
       finding("otel.no_data_received"; "medium"; "metrics \($sc.url // "endpoint")"; "The collector received no data during the interval";
         ["No receiver accepted or refused anything in \($window)", "Receiver series present: \($rcvs | map("\(.receiver) \(.signal)") | unique | join(", ") | if . == "" then "none" else . end)"];
         ["Senders cannot reach the collector or are idle. Since v0.110.0 receivers default to localhost: a gateway must bind ${env:MY_POD_IP}:4317 or 0.0.0.0:4317 (check with otelcol-lint.sh).",
          "Check the sender's OTLP endpoint, the collector Service and its endpoints (k8s-service-connectivity skill)."]; "k8s-service-connectivity")
     else empty end),

    # ------------------------------------------------------------- kubernetes
    (if $have_pods and ($allpods | length) == 0 then
       finding("otel.no_pods_matched"; "high"; "pods"; "No collector pods match the selector";
         ["The pod list is empty"]; ["List candidate pods and their labels: kubectl get pods -n <namespace> --show-labels"]; null)
     else empty end),
    ($allpods[] as $p
     | ($p | container_views) as $c
     | select($c.init | not)
     | "pod/\($p.metadata.namespace)/\($p.metadata.name) container/\($c.name)" as $obj
     | ($c.spec.resources.limits.memory // null) as $lim
     | ($c.status.lastState.terminated // null) as $last
     | (($logmap["\($p.metadata.name)/\($c.name)/previous"] // null) | last_lines(6)) as $prev_excerpt
     | (if ($last.reason // "") == "OOMKilled" then
          finding("otel.pod_oom_killed"; "high"; $obj; "Collector container was OOM-killed";
            ["Restarts: \($c.status.restartCount // 0)", "Memory limit: \($lim // "none")", "Last OOM kill: \(($last.finishedAt // null) | age($now) | human_duration) ago",
             "GOMEMLIMIT: \(([($c.spec.env // [])[] | select(.name == "GOMEMLIMIT") | (.value // "from valueFrom")] | first) // "not set")"];
            ["A collector should refuse data (memory_limiter) before the kernel kills it: memory_limiter first in every pipeline with limit_percentage about 80, and GOMEMLIMIT about 80% of the limit.",
             "Run the k8s-oom-forensics skill for limit vs working set and node pressure."]; "k8s-oom-forensics")
        elif (($c.status.restartCount // 0) > 0 and ((($last.finishedAt // null) | age($now)) // 999999) < 3600) or ($c.status.state.waiting.reason // "") == "CrashLoopBackOff" then
          (finding("otel.pod_restarting"; "high"; $obj; "Collector container keeps restarting";
            ["Restarts: \($c.status.restartCount // 0)", "Last termination: reason=\($last.reason // "unknown") exitCode=\($last.exitCode // "n/a")", "State: \($c.status.state // {} | keys | first // "unknown")\(if $c.status.state.waiting.reason then " (\($c.status.state.waiting.reason))" else "" end)"];
            ["Read the previous logs; a configuration error stops the collector at startup (validate the config with otelcol-lint.sh).", "Run the k8s-crashloop-triage skill for exit codes and probe kills."]; "k8s-crashloop-triage")
           + {excerpt: $prev_excerpt})
        elif $c.status.state.running != null and ($c.status.ready | not) then
          finding("otel.pod_not_ready"; "medium"; $obj; "Collector container is running but not ready";
            ["ready: false"]; ["A failing readiness probe removes the pod from its Service, so senders cannot reach it. Check that the health_check extension is enabled and its endpoint matches the probe."]; null)
        else empty end),
       (if $lim != null and ([($c.spec.env // [])[] | select(.name == "GOMEMLIMIT")] | length) == 0 then
          finding("otel.gomemlimit_unset"; "low"; $obj; "GOMEMLIMIT is not set although the container has a memory limit";
            ["Memory limit: \($lim)"];
            ["Upstream recommends GOMEMLIMIT at about 80% of the hard memory limit, so the Go garbage collector works harder before the kernel OOM-kills the process.", "Proposed (HUMAN-RUN): set env GOMEMLIMIT (for example \((($lim | mem_bytes) * 8 / 10 / 1048576 | floor))MiB) on the collector container. Blast radius: a rolling restart of the collector pods. Rollback: remove the variable."]; null)
        else empty end),
       ( ([($logmap["\($p.metadata.name)/\($c.name)/current"] // null), ($logmap["\($p.metadata.name)/\($c.name)/previous"] // null)] | map(log_lines) | add) as $lines
         | [$lines[] | select(test("Error: |failed to get config|invalid configuration|failed to build|cannot start pipelines|unknown type: |has invalid keys|references .* which is not configured"))] as $startup
         | [$lines[] | select(test("Exporting failed"))] as $expfail
         | [$expfail[] | select(test("Dropping data|Rejecting data"))] as $dropped
         | [$lines[] | select(test("Dropping data") and (test("Exporting failed") | not))] as $otherdrop
         | [$lines[] | select(test("sending[ _]queue is full"; "i"))] as $qfull
         | [$lines[] | select(test("memory usage is above (soft|hard) limit"; "i"))] as $memlim
         | ([$expfail[] | component_of | select(. != null)] | unique) as $comps
         | ([$expfail[] | error_of | select(. != null)] | last // null) as $err
         | (if ($startup | length) > 0 then
              (finding("otel.log_startup_error"; "critical"; $obj; "Collector logs show a startup or configuration error";
                 ["Matching lines: \($startup | length)"]; ["The collector exits on configuration errors; run otelcol-lint.sh (and otelcol-contrib validate) on the deployed configuration."]; null)
               + {excerpt: ($startup | .[-4:] | map(clip) | join("\n"))})
            else empty end),
           (if ($dropped | length) + ($otherdrop | length) > 0 then
              (finding("otel.log_data_dropped"; "critical"; $obj; "Collector logs show data being dropped";
                 ["\"Dropping data\" or \"Rejecting data\" lines: \(($dropped | length) + ($otherdrop | length)) in the last \($lines | length) log lines",
                  (if ($comps | length) > 0 then "Components: \($comps | join(", "))" else empty end), (if $err != null then "Last error: \($err | clip)" else empty end)];
                 ["Retries were exhausted (or there is no queue), so these batches are lost. Fix the export error shown; then check queue sizing."]; null)
               + {excerpt: (($dropped + $otherdrop) | .[-4:] | map(clip) | join("\n"))})
            elif ($expfail | length) > 0 then
              (finding("otel.log_export_failed"; "high"; $obj; "Collector logs show failing exports that are being retried";
                 ["\"Exporting failed\" lines: \($expfail | length) in the last \($lines | length) log lines",
                  (if ($comps | length) > 0 then "Components: \($comps | join(", "))" else empty end), (if $err != null then "Last error: \($err | clip)" else empty end)];
                 ["Retries hold data in the queue; when they run out (max_elapsed_time, default 300s) the data is dropped. Fix the error shown."]; null)
               + {excerpt: ($expfail | .[-4:] | map(clip) | join("\n"))})
            else empty end),
           (if ($qfull | length) > 0 then
              (finding("otel.log_queue_full"; "critical"; $obj; "Collector logs show a full sending queue";
                 ["\"sending queue is full\" lines: \($qfull | length)"]; ["New data is dropped or refused while the queue is full; the backend is down or slower than the input."]; null)
               + {excerpt: ($qfull | .[-3:] | map(clip) | join("\n"))})
            else empty end),
           (if ($memlim | length) > 0 then
              (finding("otel.log_memory_limiter"; "high"; $obj; "Collector logs show memory_limiter soft or hard limit activity";
                 ["Matching lines: \($memlim | length)", (if ($memlim | map(select(test("Refusing data"))) | length) > 0 then "The limiter is refusing data" else "Forced garbage collections" end)];
                 ["Memory is near the configured limit; data gets refused. Look for a growing queue (failing backend) or scale out."]; null)
               + {excerpt: ($memlim | .[-3:] | map(clip) | join("\n"))})
            else empty end)),
       (if $have_metrics and ($allpods | length) == 1 and $rss != null and $lim != null and (($lim | mem_bytes) // 0) > 0 and pct($rss; ($lim | mem_bytes)) >= 80 then
          finding("otel.memory_near_limit"; (if pct($rss; ($lim | mem_bytes)) >= 90 then "high" else "medium" end); $obj; "Collector RSS is \(pct($rss; ($lim | mem_bytes)))% of its memory limit";
            ["RSS: \($rss | human_bytes), limit: \($lim)"]; ["Close to an OOM kill; make sure memory_limiter and GOMEMLIMIT sit below the limit."]; null)
        else empty end)),
    (if $have_pods and ($have_metrics | not) and ($allpods | length) > 0 then
       ($allpods[0].metadata.name) as $pod
       | finding("otel.metrics_not_collected"; "info"; "pods"; "Internal metrics were not read (no --metrics-url)";
           ["The script cannot reach pod ports itself: port-forward is outside the read-only allowlist"];
           ["Proposed (HUMAN-RUN): kubectl port-forward -n \($allpods[0].metadata.namespace) pod/\($pod) 8888:8888, then rerun with --metrics-url http://127.0.0.1:8888/metrics. Blast radius: a local tunnel to one pod (needs pods/portforward permission). Rollback: stop the port-forward with Ctrl-C."]; null)
     else empty end)
  ]
| map({id, severity, object, title, evidence: (.evidence // []), next_steps: (.next_steps // []), route_to: (.route_to // null), excerpt: (.excerpt // null)}) as $findings
| {
    title: "OpenTelemetry Collector health",
    findings: $findings,
    notes: (
      (if $have_metrics then
         ["Window: \($secs | int)s between scrapes" + (if $up2 != null then "; collector uptime \($up2 | human_duration)" else "" end)
           + (if ($m2 | map(.raw) | map(select(endswith("_total"))) | length) > 0 then "; metric names carry the _total suffix" else "; metric names without the _total suffix" end)]
         + [$rcvs | group_by(.signal)[] | "Received \(.[0].signal): accepted +\(map(.accepted) | add | int), refused +\(map(.refused) | add | int)"]
         + [$exps[] | "Exported by \(.exporter) (\(.signal)): sent +\(.sent | int), send_failed +\(.failed | int), enqueue_failed +\(.enq | int)"
              + (($qsize["\(.exporter)|\(.signal)"] // $qsize["\(.exporter)|"] // null) as $qs | ($qcap["\(.exporter)|\(.signal)"] // $qcap["\(.exporter)|"] // null) as $qc
                 | if $qs != null and $qc != null then ", queue \($qs | int)/\($qc | int)" else "" end)]
         + (if $rss != null then ["Process RSS \($rss | human_bytes)" + (if $heap != null then ", Go heap \($heap | human_bytes)" else "" end)] else [] end)
       else [] end)
      + (if $have_pods then ["Collector pods: \($allpods | length); restarts: \([$allpods[] | container_views | .status.restartCount // 0] | add // 0)"] else [] end)
    )
  }
