# cardinality-report.jq - entry point run by ro_report for cardinality-audit.sh.
# Every capture arrives as $name (slurped); the analysis lives in cardinality.jq.
include "cardinality";

{options: $options[0], tsdb: $tsdb[0], buildinfo: $buildinfo[0], runtimeinfo: $runtimeinfo[0],
 churn: $churn[0], scrape_jobs: $scrape_jobs[0], scrape_max: $scrape_max[0], scrape_total: $scrape_total[0],
 churn_jobs: $churn_jobs[0], histogram_counts: $histogram_counts[0], rules: $rules[0],
 label_values: $label_values[0], label_series: $label_series[0], metric_series: $metric_series[0],
 focus_count: $focus_count[0], focus_labels: $focus_labels[0], focus_series: $focus_series[0],
 focus_values: $focus_values[0]}
| report($now)
