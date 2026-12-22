# otelcol-lint.jq - static review of OpenTelemetry Collector configuration.
# Inputs (from otelcol-lint.sh via ro_report): $configs ([{path, docs}]),
# $options ({replicas}), $validate (null or {binary, version, exit_code, output}).
# Output: {title, findings, notes} (common report schema, see _render.jq).
include "_k8s";
include "otelcol_components";

def ctype: split("/")[0];
def defined_in($o): . as $k | (($o | type) == "object" and ($o | has($k)));
def cap: (.[0:1] | ascii_upcase) + .[1:];
def obj_or_empty: if type == "object" then . else {} end;
def arr_or_empty: if type == "array" then . else [] end;
def truthy: . == true or . == "true";
def mask_url: if type == "string" then gsub("(?<s>[A-Za-z][A-Za-z0-9+.-]*://)[^/@\\s]+@"; "\(.s)[REDACTED]@") else . end;
def canon($class): . as $t | (otelcol_aliases[$class][$t] // $t);
def signal_words: ["traces", "metrics", "logs", "profiles"];

# Host part of an endpoint ("host:port", "scheme://host:port/path", "[::1]:4317").
def endpoint_host:
  sub("^[A-Za-z][A-Za-z0-9+.-]*://"; "") | sub("/.*$"; "") | sub("^[^@]*@"; "")
  | if startswith("[") then ((capture("^\\[(?<h>[^\\]]*)\\]") // {}).h // "")
    else sub(":[^:]*$"; "")
    end;
def is_placeholder: test("\\$\\{");
def is_local_host: test("^(localhost|127\\.[0-9.]+|::1|0:0:0:0:0:0:0:1)$"; "i");
def is_private_host:
  test("^(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)") or test("\\.(svc|cluster\\.local|local|internal)$") or (test("\\.") | not);
def is_unspecified_bind:
  if type != "string" then false
  else test("^(0\\.0\\.0\\.0|\\[::\\]|::)(:|$)") or test("^:[0-9]+$")
  end;

# Exporter-level batching (sending_queue.batch) is on.
def exporter_batching:
  (.sending_queue // null) as $q
  | ($q | type) == "object" and ($q.enabled != false and $q.enabled != "false")
    and ($q | has("batch")) and ((($q.batch // {}) | obj_or_empty | .enabled) != false);

def no_helper_exporters: ["debug", "nop", "file"];

($configs[0] // []) as $files
| ($options[0] // {}) as $opts
| ($validate[0] // null) as $val
| [ $files[] | .path as $p | (.docs // [])[]
    | if type != "object" then empty
      elif .kind == "OpenTelemetryCollector" then
        (.spec.config // null) as $c
        | if ($c | type) == "object" then {path: $p, config: $c}
          else {path: $p, config: null, note: "\($p): OpenTelemetryCollector spec.config is not an object (v1alpha1 string form); extract it to a file and lint that"}
          end
      elif has("receivers") or has("exporters") or has("service") or has("processors") or has("extensions") or has("connectors") then {path: $p, config: .}
      else empty
      end ] as $docs
| (reduce ($docs[] | .config | select(. != null)) as $c ({}; . * $c)) as $cfg
| ($cfg.receivers | obj_or_empty) as $R
| ($cfg.processors | obj_or_empty) as $P
| ($cfg.exporters | obj_or_empty) as $E
| ($cfg.connectors | obj_or_empty) as $C
| ($cfg.extensions | obj_or_empty) as $X
| ($cfg.service | obj_or_empty) as $S
| ($S.extensions | arr_or_empty) as $enabled_ext
| [ ($S.pipelines | obj_or_empty) | to_entries[]
    | {id: .key, signal: (.key | ctype), v: (.value | obj_or_empty)}
    | . + {receivers: (.v.receivers | arr_or_empty), processors: (.v.processors | arr_or_empty), exporters: (.v.exporters | arr_or_empty)}
    | del(.v) ] as $pipes
| ([$pipes[] | .receivers[], .processors[], .exporters[]] | unique) as $referenced
| ([$pipes[] | .exporters[] | select(defined_in($C))] | unique) as $conn_as_exp
| ([$pipes[] | .receivers[] | select(defined_in($C))] | unique) as $conn_as_rcv
| ([$E | to_entries[] | select((.key | ctype | canon("exporter")) == "load_balancing")] | length > 0) as $has_lb
| ([$X | keys[] | select((ctype | canon("extension")) == "memory_limiter") | select(. as $k | $enabled_ext | index($k))] | length > 0) as $ml_extension
| [
    # ---- configuration was found at all
    (if ($docs | map(select(.config != null)) | length) == 0 then
       finding("otel.not_a_collector_config"; "high"; "config"; "No OpenTelemetry Collector configuration found in the input";
         ["Files: \([$files[].path] | join(", "))", "None of the documents has receivers, processors, exporters, connectors, extensions or service keys"];
         ["Pass the collector config file itself (the value of the ConfigMap key, not the ConfigMap): kubectl get configmap <name> -n <namespace> -o jsonpath='{.data.<key>}' > collector.yaml"]; null)
     else empty end),

    # ---- pipelines are structurally valid
    (if ($docs | map(select(.config != null)) | length) > 0 and ($pipes | length) == 0 then
       finding("otel.pipeline_invalid"; "critical"; "service.pipelines"; "No pipelines are defined, so the collector refuses to start";
         ["service.pipelines is missing or empty"]; ["Define at least one pipeline under service.pipelines (traces, metrics, logs or profiles) with receivers and exporters."]; null)
     else empty end),
    ($pipes[] | . as $pl
     | ([ (if (signal_words | index($pl.signal)) == null then "unknown signal type \"\($pl.signal)\" (expected traces, metrics, logs or profiles)" else empty end),
          (if ($pl.receivers | length) == 0 then "no receivers" else empty end),
          (if ($pl.exporters | length) == 0 then "no exporters" else empty end) ]) as $probs
     | if ($probs | length) > 0 then
         finding("otel.pipeline_invalid"; "critical"; "pipeline/\($pl.id)"; "Pipeline \($pl.id) is invalid, so the collector refuses to start";
           ["Problems: \($probs | join("; "))"]; ["Every pipeline needs a known signal type, at least one receiver and at least one exporter."]; null)
       else empty end),

    # ---- references to undefined components
    ($pipes[] | . as $pl
     | ([ ($pl.receivers[] | select((defined_in($R)) or (defined_in($C)) | not) | "receiver \(.)"),
          ($pl.processors[] | select(defined_in($P) | not) | "processor \(.)"),
          ($pl.exporters[] | select((defined_in($E)) or (defined_in($C)) | not) | "exporter \(.)") ]) as $missing
     | if ($missing | length) > 0 then
         finding("otel.undefined_component"; "critical"; "pipeline/\($pl.id)"; "Pipeline \($pl.id) references components that are not defined";
           ["Undefined: \($missing | join(", "))", "Defined receivers: \($R | keys | join(", ")); processors: \($P | keys | join(", ")); exporters: \($E | keys | join(", ")); connectors: \($C | keys | join(", "))"];
           ["The collector fails at startup with \"references ... which is not configured\". Fix the name (IDs are type[/name]) or define the component."]; null)
       else empty end),
    ([$enabled_ext[] | select(defined_in($X) | not)] as $missing
     | if ($missing | length) > 0 then
         finding("otel.undefined_component"; "critical"; "service.extensions"; "service.extensions lists extensions that are not defined";
           ["Undefined: \($missing | join(", "))", "Defined extensions: \($X | keys | join(", "))"]; ["Define the extension under extensions: or remove it from service.extensions."]; null)
       else empty end),

    # ---- connectors must be used on both sides with a supported signal pair
    ($C | keys[] as $cid
     | ($cid | ctype | canon("connector")) as $ct
     | [$pipes[] | select(.exporters | index($cid)) | .signal] as $exp_sigs
     | [$pipes[] | select(.receivers | index($cid)) | .signal] as $rcv_sigs
     | (otelcol_components.connector[$ct] // null) as $pairs
     | if ($exp_sigs | length) == 0 and ($rcv_sigs | length) == 0 then empty
       elif ($exp_sigs | length) == 0 or ($rcv_sigs | length) == 0 then
         finding("otel.connector_unpaired"; "critical"; "connector/\($cid)"; "Connector \($cid) is used on only one side, so the collector refuses to start";
           ["Used as exporter in: \($exp_sigs | unique | join(", ") | if . == "" then "none" else . end)", "Used as receiver in: \($rcv_sigs | unique | join(", ") | if . == "" then "none" else . end)"];
           ["A connector must be an exporter of one pipeline and a receiver of another."]; null)
       elif $pairs == null then empty
       else
         ($exp_sigs | unique | map(. as $a | select([$rcv_sigs[] | "\($a)_to_\(.)"] | map(. as $x | $pairs | index($x)) | all(. == null)))) as $bad_exp
         | ($rcv_sigs | unique | map(. as $b | select([$exp_sigs[] | "\(.)_to_\($b)"] | map(. as $x | $pairs | index($x)) | all(. == null)))) as $bad_rcv
         | if ($bad_exp | length) > 0 or ($bad_rcv | length) > 0 then
             finding("otel.unsupported_signal"; "critical"; "connector/\($cid)"; "Connector \($cid) has no supported signal pair for some of its pipelines";
               ["Supported pairs (\(otelcol_table_version) metadata): \($pairs | join(", "))", "Exporter side: \($exp_sigs | unique | join(", ")); receiver side: \($rcv_sigs | unique | join(", "))"];
               ["The collector fails with \"used as exporter in ... pipeline but not used in any supported receiver pipeline\". Connect it between pipelines of a supported pair."]; null)
           else empty end
       end),

    # ---- receivers, processors and exporters used with a signal they do not support
    ($pipes[] | . as $pl
     | ( ($pl.receivers[] | select(defined_in($R)) | {class: "receiver", id: .}),
         ($pl.processors[] | select(defined_in($P)) | {class: "processor", id: .}),
         ($pl.exporters[] | select(defined_in($E)) | {class: "exporter", id: .}) )
     | . as $c
     | ($c.id | ctype | canon($c.class)) as $t
     | (otelcol_components[$c.class][$t] // null) as $sigs
     | if $sigs == null or (signal_words | index($pl.signal)) == null then empty
       elif ($sigs | index($pl.signal)) != null then empty
       else
         finding("otel.unsupported_signal"; "critical"; "\($c.class)/\($c.id)"; "\($c.class | cap) \($c.id) does not support \($pl.signal), but pipeline \($pl.id) uses it";
           ["\($t) supports: \($sigs | join(", ")) (\(otelcol_table_version) component metadata)", "Pipeline: \($pl.id)"];
           ["The collector refuses to start (\"telemetry type is not supported\"). Move the component to a pipeline of a supported signal, or use a component that supports \($pl.signal)."]; null)
       end),

    # ---- defined but unused components
    ( ([$R | keys[] | {class: "receiver", id: ., sev: "medium"}] + [$P | keys[] | {class: "processor", id: ., sev: "low"}]
       + [$E | keys[] | {class: "exporter", id: ., sev: "medium"}] + [$C | keys[] | {class: "connector", id: ., sev: "low"}])[]
      | . as $c
      | select(($referenced | index($c.id)) == null)
      | finding("otel.unused_component"; $c.sev; "\($c.class)/\($c.id)"; "\($c.class | cap) \($c.id) is defined but not used in any pipeline";
          ["Not referenced by any of: \($pipes | map(.id) | join(", ") | if . == "" then "(no pipelines)" else . end)", "The collector ignores unused components silently"];
          [(if $c.class == "exporter" then "If data should reach this exporter, add it to the pipeline's exporters list; otherwise remove it."
            elif $c.class == "receiver" then "Nothing listens on this receiver; add it to a pipeline or remove it."
            else "Add it to a pipeline or remove it." end)]; null)),
    ($X | keys[] as $x
     | select(($enabled_ext | index($x)) == null)
     | finding("otel.extension_not_enabled"; "medium"; "extension/\($x)"; "Extension \($x) is configured but not enabled in service.extensions";
         (["Enabled extensions: \($enabled_ext | join(", ") | if . == "" then "none" else . end)"]
          + (if ($x | ctype | canon("extension")) == "health_check" then ["Without it the health endpoint (default localhost:13133) is not served, so liveness/readiness probes that use it fail"] else [] end)
          + (if ($x | ctype | test("storage")) then ["A sending_queue.storage reference to it fails at startup"] else [] end));
         ["Add \($x) to service.extensions, or delete its configuration."]; null)),

    # ---- removed, deprecated and renamed component types
    ( ([$R | keys[] | {class: "receiver", id: .}] + [$P | keys[] | {class: "processor", id: .}] + [$E | keys[] | {class: "exporter", id: .}]
       + [$C | keys[] | {class: "connector", id: .}] + [$X | keys[] | {class: "extension", id: .}])[]
      | . as $c | ($c.id | ctype) as $raw | ($raw | canon($c.class)) as $t
      | (otelcol_removed[$c.class][$raw] // null) as $rm
      | (otelcol_deprecated[$c.class][$t] // null) as $dep
      | (if $rm != null then
           finding("otel.removed_component"; "critical"; "\($c.class)/\($c.id)"; "\($c.class | cap) type \($raw) was removed upstream in \($rm.removed)";
             ["Collectors at \($rm.removed) or later fail at startup with an unknown type error for \($raw)", "Replacement: \($rm.replacement)"];
             ["Proposed (HUMAN-RUN): replace \($c.id) with \($rm.replacement) in the configuration source, roll it out to one instance first, and confirm data arrives. Blast radius: every pipeline using \($c.id). Rollback: restore the previous configuration (on a collector older than \($rm.removed))."]; null)
         else empty end),
        (if $dep != null then
           finding("otel.deprecated_component"; "low"; "\($c.class)/\($c.id)"; "\($c.class | cap) \($t) is \($dep.status) upstream";
             (["Status in \(otelcol_table_version) metadata: \($dep.status) for \($dep.signals | join(", "))\(if $dep.date != "" then " since \($dep.date)" else "" end)"]
              + (if $t == "batch" and $c.class == "processor" then ["Exporter-level batching becomes the default in v0.171.0 and removal of the batch processor is planned for v0.177.0 (upstream migration guide)", "On collectors older than v0.167.0 the batch processor is not deprecated and remains the usual choice"] else [] end));
             [(if $dep.migration != "" then "Migration: \($dep.migration)" else "Plan a replacement before the component is removed." end),
              (if $t == "batch" and $c.class == "processor" then "Proposed (HUMAN-RUN): remove batch from the pipelines and set sending_queue: {batch: {enabled: true}} on each exporter (raise sending_queue.queue_size, which now holds unbatched requests), or use the queue_batch processor. Blast radius: export request sizes and queue capacity of those exporters. Rollback: restore the batch processor in the pipelines." else empty end)]; null)
         else empty end),
        (if $raw != $t then
           finding("otel.deprecated_alias"; "info"; "\($c.class)/\($c.id)"; "\($c.class | cap) type \($raw) is a deprecated alias of \($t)";
             ["\(otelcol_table_version) metadata: type \($t), deprecated_type \($raw)"];
             ["Still accepted; rename to \($t) only on collectors that already know the new name (older versions accept only \($raw))."]; null)
         else empty end)),

    # ---- processor order and presence: memory_limiter and batching
    ($pipes[] | . as $pl
     | ([$pl.processors | range(0; length) as $i | select((.[$i] | ctype | canon("processor")) == "memory_limiter") | $i]) as $ml_idx
     | if ($ml_idx | length) > 0 and $ml_idx[0] > 0 then
         finding("otel.memory_limiter_not_first"; "medium"; "pipeline/\($pl.id)"; "memory_limiter is not the first processor in pipeline \($pl.id)";
           ["Processors: \($pl.processors | join(" -> "))", "memory_limiter is at position \($ml_idx[0] + 1)"];
           ["Upstream recommends memory_limiter first, so it refuses data before other processors buffer it and backpressure reaches the receivers.", "Proposed (HUMAN-RUN): move memory_limiter to the front of this pipeline's processors list. Blast radius: this pipeline's processing order. Rollback: restore the previous order."]; null)
       elif ($ml_idx | length) == 0 and ($ml_extension | not) and (signal_words | index($pl.signal)) != null then
         finding("otel.memory_limiter_missing"; "medium"; "pipeline/\($pl.id)"; "Pipeline \($pl.id) has no memory_limiter processor";
           ["Processors: \($pl.processors | join(" -> ") | if . == "" then "none" else . end)"];
           ["Upstream recommends memory_limiter as the first processor of every pipeline plus GOMEMLIMIT at about 80% of the memory limit, so overload is refused instead of ending in an OOM kill.", "Proposed (HUMAN-RUN): add memory_limiter (check_interval: 1s, limit_percentage: 80, spike_limit_percentage: 20) first in this pipeline. Blast radius: data is refused under memory pressure instead of the process dying. Rollback: remove it from the pipeline."]; null)
       else empty end),
    ($pipes[] | . as $pl
     | ([$pl.processors[] | ctype | canon("processor") | select(. == "batch" or . == "queue_batch")] | length > 0) as $proc_batch
     | ([$pl.processors[] | ctype | canon("processor") | select(. == "batch")] | length > 0) as $legacy_batch
     | [$pl.exporters[] | select(defined_in($E)) | select((ctype | canon("exporter")) as $t | no_helper_exporters | index($t) | not)] as $net
     | [$net[] | select($E[.] | obj_or_empty | exporter_batching)] as $exp_batch
     | if ($net | length) > 0 and ($proc_batch | not) and ($exp_batch | length) == 0 then
         finding("otel.no_batching"; "medium"; "pipeline/\($pl.id)"; "Pipeline \($pl.id) sends unbatched requests to \($net | join(", "))";
           ["No batch or queue_batch processor, and no exporter has sending_queue.batch enabled", "Exporter-level batching is disabled by default until v0.171.0 (planned) unless the pkg.exporterhelper.queueBatchEnabled feature gate is on"];
           ["Without batching every incoming request becomes an export request: more RPCs, worse compression, earlier throttling and queue saturation.", "Proposed (HUMAN-RUN): set sending_queue: {batch: {enabled: true}} on \($net | join(", ")) (on collectors before exporter-level batching exists, add a batch processor last). Blast radius: request sizes and latency of those exporters. Rollback: remove the batch setting."]; null)
       elif $legacy_batch and ($exp_batch | length) > 0 then
         finding("otel.double_batching"; "low"; "pipeline/\($pl.id)"; "Pipeline \($pl.id) batches twice: batch processor plus exporter batching";
           ["Exporters with sending_queue.batch: \($exp_batch | join(", "))"];
           ["The collector warns about this at startup. Keep exporter-level batching and remove the batch processor."]; null)
       else empty end),

    # ---- exporters: queue, retry, debug verbosity, TLS
    ($E | to_entries[] | .key as $id | (.value | obj_or_empty) as $e | ($id | ctype | canon("exporter")) as $t
     | select(($referenced | index($id)) != null)
     | select(no_helper_exporters | index($t) | not)
     | (if ($e.sending_queue | obj_or_empty | .enabled) == false or ($e.sending_queue | obj_or_empty | .enabled) == "false" then
          finding("otel.exporter_no_queue"; "medium"; "exporter/\($id)"; "Exporter \($id) has its sending queue disabled";
            ["sending_queue.enabled: false"];
            ["Without a queue every backend slowdown blocks or fails the pipeline and data is rejected to the senders.", "Proposed (HUMAN-RUN): enable sending_queue (consider storage: file_storage for a persistent queue). Blast radius: memory (or disk) used by the queue. Rollback: set enabled: false again."]; null)
        elif $t == "load_balancing" and (($e | has("sending_queue")) | not) then
          finding("otel.exporter_no_queue"; "low"; "exporter/\($id)"; "load_balancing exporter \($id) has no top-level sending_queue";
            ["The load_balancing exporter disables its own queue, retry and timeout by default; only the per-backend otlp sub-exporters have them"];
            ["Upstream suggests enabling the top-level sending_queue and retry_on_failure in elastic environments so data can be re-routed when backends change."]; null)
        else empty end),
       (if ($e.retry_on_failure | obj_or_empty | .enabled) == false or ($e.retry_on_failure | obj_or_empty | .enabled) == "false" then
          finding("otel.exporter_no_retry"; "medium"; "exporter/\($id)"; "Exporter \($id) has retry_on_failure disabled";
            ["retry_on_failure.enabled: false"];
            ["Any transient backend error drops the batch immediately (\"Exporting failed. Dropping data.\").", "Proposed (HUMAN-RUN): enable retry_on_failure (defaults: initial_interval 5s, max_interval 30s, max_elapsed_time 300s). Blast radius: queue occupancy during outages. Rollback: disable it again."]; null)
        elif $t == "load_balancing" and (($e | has("retry_on_failure")) | not) then
          finding("otel.exporter_no_retry"; "low"; "exporter/\($id)"; "load_balancing exporter \($id) has no top-level retry_on_failure";
            ["Disabled by default for load_balancing; a failed backend is not retried on another backend"];
            ["Enable retry_on_failure at the load_balancing level if backends scale up and down."]; null)
        else empty end),
       ( ([$e.endpoint, $e.protocol.otlp.endpoint] | map(select(type == "string")) | first // null) as $ep
         | ([$e.tls.insecure, $e.insecure, $e.protocol.otlp.tls.insecure] | any(truthy)) as $insecure
         | ($ep | if . == null then null else endpoint_host end) as $host
         | (($ep // "") | startswith("http://")) as $plain_http
         | if ($insecure or $plain_http) and ($host == null or ($host | is_local_host | not)) then
             finding("otel.tls_insecure_remote"; (if $host == null or ($host | is_placeholder) or ($host | is_private_host) then "medium" else "high" end); "exporter/\($id)";
               "Exporter \($id) sends telemetry without TLS to a non-local endpoint";
               ["Endpoint: \($ep // "(resolved by \($t))" | mask_url)", (if $insecure then "tls.insecure: true (plaintext connection)" else "http:// scheme (plaintext)" end),
                (if $host != null and ($host | is_placeholder) then "The host comes from a placeholder; it could not be checked" else empty end)];
               ["Telemetry (and any auth headers) travel in clear text and the backend is not authenticated.", "Proposed (HUMAN-RUN): remove insecure: true, use https:// or set tls.ca_file to the backend CA (mTLS with cert_file/key_file where required). Blast radius: exports from this exporter fail until the backend presents a trusted certificate. Rollback: restore the previous tls block."]; null)
           else empty end),
       (if ([$e.tls.insecure_skip_verify, $e.protocol.otlp.tls.insecure_skip_verify] | any(truthy)) then
          finding("otel.tls_skip_verify"; "medium"; "exporter/\($id)"; "Exporter \($id) does not verify the backend's TLS certificate";
            ["tls.insecure_skip_verify: true"];
            ["The connection is encrypted but not authenticated (open to interception). Set tls.ca_file to the backend's CA instead."]; null)
        else empty end)),
    ($E | to_entries[] | select((.key | ctype | canon("exporter")) == "debug") | .key as $id
     | select(($referenced | index($id)) != null)
     | select((.value | obj_or_empty | .verbosity) == "detailed")
     | finding("otel.debug_detailed"; "medium"; "exporter/\($id)"; "Exporter \($id) (debug) prints every record at detailed verbosity";
         ["verbosity: detailed", "Used in: \([$pipes[] | select(.exporters | index($id)) | .id] | join(", "))"];
         ["Detailed output logs every span, data point and log record with all attributes: heavy CPU and log volume, and attribute values (possibly personal data or tokens) end up in the collector logs.", "Use verbosity: basic (the default) or normal, or remove debug from production pipelines."]; null)),

    # ---- bind addresses
    ( ( ($R | to_entries[] | {class: "receiver", id: .key, v: .value}), ($X | to_entries[] | {class: "extension", id: .key, v: .value}) )
      | . as $c
      | [($c.v // {}) | paths(type == "string") as $path | select(($path[-1] | tostring) as $k | $k == "endpoint" or $k == "listen_address")
         | {path: ($path | map(tostring) | join(".")), value: ($c.v | getpath($path))}] as $eps
      | [$eps[] | select(.value | is_unspecified_bind)] as $wide
      | if ($wide | length) > 0 then
          finding("otel.bind_all_interfaces"; "low"; "\($c.class)/\($c.id)"; "\($c.class | cap) \($c.id) listens on all network interfaces";
            [($wide[] | "\(.path): \(.value)"), "Since v0.110.0 (feature gate component.UseLocalHostAsDefaultHost, stable) server endpoints default to localhost; this config opts back in to every interface"];
            ["Inside a container or pod this is often required, but bind to the specific address instead where possible: ${env:MY_POD_IP}:<port> from the downward API in Kubernetes, or the service name in Docker Compose.", "Limit who can reach the port with a NetworkPolicy, security group or host firewall."]; null)
        else empty end),
    (($S.telemetry.metrics.readers | arr_or_empty)[] | (.pull.exporter.prometheus // null) as $pr
     | select($pr != null and (($pr.host // "") | is_unspecified_bind))
     | finding("otel.bind_all_interfaces"; "low"; "service.telemetry"; "Internal metrics are served on all network interfaces";
         ["service.telemetry.metrics.readers pull prometheus host: \($pr.host), port: \($pr.port // 8888)", "The default host is 127.0.0.1"];
         ["Needed when something outside the pod or container scrapes the collector; restrict access to the port with a NetworkPolicy or firewall."]; null)),
    ($R | to_entries[] | select((.key | ctype | canon("receiver")) == "otlp") | .key as $id | (.value | obj_or_empty | .protocols | obj_or_empty) as $pr
     | [$pr | to_entries[] | select((.value | obj_or_empty | has("endpoint")) | not) | .key] as $implicit
     | select(($implicit | length) > 0)
     | finding("otel.receiver_default_localhost"; "low"; "receiver/\($id)"; "OTLP receiver \($id) uses the default endpoint, which is localhost";
         ["Protocols without an endpoint: \($implicit | join(", ")) (defaults localhost:4317 for grpc, localhost:4318 for http since v0.110.0)"];
         ["Fine for an agent that only receives from its own pod or host; a gateway or Deployment receiving from other pods must bind to ${env:MY_POD_IP}:4317 (or 0.0.0.0), otherwise clients get connection refused."]; null)),

    # ---- internal telemetry settings
    (if ($S.telemetry.metrics | obj_or_empty | has("address")) then
       finding("otel.telemetry_address_ignored"; "medium"; "service.telemetry"; "service.telemetry.metrics.address is ignored since v0.123.0";
         ["address: \($S.telemetry.metrics.address)"];
         ["Internal metrics are then served on the default 127.0.0.1:8888, so scrapers that used the old address get nothing.", "Proposed (HUMAN-RUN): replace address with readers: [{pull: {exporter: {prometheus: {host: <host>, port: <port>}}}}]. Blast radius: the collector's own metrics endpoint. Rollback: restore the previous telemetry block."]; null)
     else empty end),
    (if ($S.telemetry.metrics.level // "") == "none" then
       finding("otel.telemetry_metrics_disabled"; "low"; "service.telemetry"; "Collector internal metrics are disabled (level: none)";
         ["service.telemetry.metrics.level: none"];
         ["Without internal metrics there is no visibility into refused, failed or queued data; use level: normal (the default)."]; null)
     else empty end),

    # ---- tail sampling needs trace-aware load balancing across replicas
    ([$pipes[] | select(.signal == "traces") | select([.processors[] | ctype | canon("processor")] | index("tail_sampling")) | .id] as $ts
     | if ($ts | length) == 0 then empty
       elif ($opts.replicas // null) == 1 then
         finding("otel.tail_sampling_no_lb"; "info"; "pipeline/\($ts | join(","))"; "tail_sampling runs on a single replica";
           ["--replicas 1"]; ["Before scaling out, add a load_balancing tier with routing_key: traceID in front of this collector."]; null)
       elif $has_lb and ([$E | to_entries[] | select((.key | ctype | canon("exporter")) == "load_balancing") | (.value | obj_or_empty | .routing_key // "traceID")] | all(. == "traceID")) then empty
       else
         finding("otel.tail_sampling_no_lb"; (if ($opts.replicas // 0) > 1 then "high" else "medium" end); "pipeline/\($ts | join(","))";
           "tail_sampling needs every span of a trace on the same collector instance";
           ["Pipelines with tail_sampling: \($ts | join(", "))", (if ($opts.replicas // 0) > 1 then "Replicas: \($opts.replicas)" else "Replica count unknown (pass --replicas N)" end),
            (if $has_lb then "A load_balancing exporter here routes by something other than traceID" else "No load_balancing exporter with routing_key: traceID in this config" end)];
           ["With more than one replica behind a plain Service, spans of one trace land on different instances and each samples an incomplete trace (broken traces, wrong decisions).", "Proposed (HUMAN-RUN): deploy a first collector tier with the load_balancing exporter (routing_key: traceID, resolver k8s or dns pointing at a headless Service of this tier). Blast radius: all trace traffic is re-routed through the new tier. Rollback: point senders back at this tier directly."]; null)
       end),

    # ---- upstream validator
    (if $val != null and ($val.exit_code // 0) != 0 then
       (finding("otel.validate_failed"; "critical"; "config"; "\($val.binary) validate rejects the configuration";
          ["Exit code: \($val.exit_code)", "Validator: \($val.version // $val.binary)"];
          ["Fix the error in the excerpt; the collector refuses to start with this configuration."]; null)
        + {excerpt: ($val.output | last_lines(12))})
     else empty end)
  ] as $findings
| {
    title: "OpenTelemetry Collector config lint",
    findings: $findings,
    notes: (
      [ "Pipelines: " + ($pipes | map("\(.id) [\(.receivers | join(", "))] -> [\(.processors | join(", "))] -> [\(.exporters | join(", "))]") | join("; ") | if . == "" then "none" else . end) ]
      + [$docs[] | .note // empty]
      + ([ ($R | keys[] | {class: "receiver", id: .}), ($P | keys[] | {class: "processor", id: .}), ($E | keys[] | {class: "exporter", id: .}), ($C | keys[] | {class: "connector", id: .}) ]
         | map(. as $c | ($c.id | ctype) as $raw | select((otelcol_components[$c.class][$raw | canon($c.class)] // null) == null and (otelcol_removed[$c.class][$raw] // null) == null) | "\($c.class)/\($raw)") | unique
         | if length > 0 then ["Not in the bundled \(otelcol_table_version) component table (signal support not checked): \(join(", "))"] else [] end)
      + (if $val == null then ["Upstream validate not run (no otelcol-contrib or otelcol on PATH, --no-validate, or a replay)."]
         elif ($val.exit_code // 0) == 0 then ["\($val.binary) validate accepted the configuration (\($val.version // "version unknown"))."]
         else [] end)
    )
  }
