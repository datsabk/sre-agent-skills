# Checks and their limits

Sources: the Prometheus docs (`docs/querying/functions.md`, `docs/configuration/alerting_rules.md`),
`model/rulefmt` and `rules/alerting.go` in prometheus/prometheus, the recording-rule naming
practices (prometheus/docs `docs/practices/rules.md`), and Grafana's `$__rate_interval` docs.

## How expressions are inspected

The script does not embed a PromQL parser. It tokenizes each expression in jq (strings,
`{...}` matchers, `[...]` ranges, identifiers, parentheses, operators) and tracks a stack of
function calls, aggregations and their `by`/`without` lists. From that it knows, for every
metric reference, which functions enclose it, and for every range which function consumes it.
When promtool is installed it is the authority on syntax and types; the jq checks add the
semantic ones promtool does not do.

What it can see:

- metric names, their enclosing functions and aggregations (innermost first)
- `by (...)`/`without (...)` before or after the aggregated expression
- range windows `[5m]` and subquery ranges `[1h:1m]`
- regex matchers inside `{...}`, and `$labels.X`, `.Labels.X` and `index $labels "X"` in templates

What it cannot see (no false confidence):

- metric types: counter vs gauge is guessed from names (`_total`, `_count`, `_sum`, `_bucket`
  vs `_bytes`, `_ratio`, `_info`, ...); native histograms look like gauges to `rate_on_gauge`
- the real scrape interval of each job (pass `--scrape-interval`)
- label sets after binary operations with `on()`/`ignoring()`, `group_left`/`group_right` or
  `or`, and after `label_replace`/`label_join`: the `$labels` check is skipped for those
- recording rule outputs (names with `:`) are not judged as counters or gauges
- whether a heartbeat or `absent()` alert exists in files you did not pass

## The checks

| Check | Rule | Why |
|---|---|---|
| Counters | `rate`, `irate`, `increase`, `resets` only on counters; counters need one of them before aggregation | The functions docs: these "should only be used with counters"; take `rate()` first, then aggregate, or resets are missed. `delta`, `idelta`, `deriv` are for gauges |
| Windows | The range of `rate`-family functions must be at least 4x the scrape interval; under 2x is high | `rate()` needs two samples in the window; 4x tolerates missed or late scrapes (Grafana's `$__rate_interval` uses the same factor) |
| `histogram_quantile` | Classic `_bucket` aggregations must keep `le` (`by (..., le)` or a `without` that does not list `le`) | Required by `histogram_quantile()` for classic histograms; native histograms need no `le` |
| `for:` | Every symptom alert needs `for:`; `up == 0`/`up < 1` without it is high; `vector(1)` heartbeats are exempt | Without `for:` one evaluation fires the alert |
| `irate` in alerts | Low | The docs: use `rate()` for alerts, `irate()` only for graphing volatile counters |
| Labels and annotations | `severity` label; `summary`, `description`, `runbook_url` annotations | Routing and actionability |
| `$labels` | `$labels` contains only the expression's output labels (verified in `rules/alerting.go`), not the rule's own `labels:` | A label removed by `sum by (...)` renders as an empty string |
| Duplicates | Same alert name with identical labels; repeated group names in one file | Prometheus refuses files with repeated group names; promtool lints duplicate rules |
| Naming | Recording rules match `level:metric:operations` | Prometheus naming practices; the suggestion takes `level` from `by (...)`, strips `_total` after `rate()`, and names the operation (`rate5m`) |
| Matchers | `=~".*"` filters nothing (low); `!~".*"` never matches (high) | Usually a dashboard variable left at "All" |
| Coverage | At least one `vector(1)` heartbeat and one `absent()`/`absent_over_time()` | Detect a dead pipeline and vanished targets |

## promtool

`promtool check rules` runs in live mode only and its output is stored as the `promtool`
capture, so `--from-dir` replays are deterministic. Plain rule files are checked as they are
(line numbers refer to your file). For PrometheusRule resources the script extracts
`spec.groups` (dropping the Thanos-only `partial_response_strategy`) into a temporary file, so
promtool's line numbers refer to that extract, not to the manifest. Lint warnings (duplicate
rules) exit 0 and are reported as `rules.promtool_lint`.
