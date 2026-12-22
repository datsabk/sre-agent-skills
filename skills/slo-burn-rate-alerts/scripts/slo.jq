# slo.jq - multi-window, multi-burn-rate alerting rules for one SLO, and the
# error-budget arithmetic behind them (Google SRE Workbook, "Alerting on SLOs").
# Input (from slo-burn-rate.sh): $slo (slo.json: service, objective, window,
# errors, total, labels) and $now.
# Output: {title, findings, notes} (common report schema, used by --explain and
# --json) plus yaml (the Prometheus rules file as text) and warnings (stderr in
# YAML mode).
include "_k8s";

# ---- exact decimals ---------------------------------------------------------
# A decimal is {n: integer, s: scale} = n / 10^s. Integers keep the output
# identical on jq 1.6 and 1.7+, which print floats differently.

def pow10($k): reduce range(0; $k) as $i (1; . * 10);

# "99.9" -> {n: 999, s: 1}
def dec_parse:
  split(".") as $p
  | {n: (($p[0] + ($p[1] // "")) | tonumber), s: (($p[1] // "") | length)};

def dec_mul($a; $b): {n: ($a.n * $b.n), s: ($a.s + $b.s)};

# Round half up to an integer: $a / $b for positive integers.
def round_div($a; $b): ((2 * $a + $b) / (2 * $b)) | floor;

# Decimal -> shortest exact string ("0.0144", "43.2", "6").
def dec_str:
  . as $d
  | ($d.n | tostring) as $digits
  | if $d.s == 0 then $digits
    else
      (([range(0; ($d.s + 1 - ($digits | length)))] | map("0") | join("")) + $digits)
      | .[0:(length - $d.s)] + "." + .[(length - $d.s):]
      | sub("0+$"; "")
      | sub("\\.$"; "")
    end;

# $num / $den as a percentage rounded to two decimals ("2", "2.14").
def pct_str($num; $den): {n: round_div($num * 10000; $den), s: 2} | dec_str;

# ---- SLO parameters -----------------------------------------------------------

# Recording-rule ranges, and the four alert conditions of the workbook's
# multiwindow, multi-burn-rate example (short window = 1/12 of the long one).
def ranges: ["5m", "30m", "1h", "2h", "6h", "1d", "3d"];
def windows:
  [
    {id: "page_fast_burn", severity: "page", burn: "14.4", long: "1h", long_s: 3600, short: "5m"},
    {id: "page_slow_burn", severity: "page", burn: "6", long: "6h", long_s: 21600, short: "30m"},
    {id: "ticket_fast_burn", severity: "ticket", burn: "3", long: "1d", long_s: 86400, short: "2h"},
    {id: "ticket_slow_burn", severity: "ticket", burn: "1", long: "3d", long_s: 259200, short: "6h"}
  ];

def window_seconds:
  capture("^(?<n>[0-9]+)(?<u>[hdw])$") | (.n | tonumber) * {"h": 3600, "d": 86400, "w": 604800}[.u];

def alert_name($severity): if $severity == "page" then "ErrorBudgetBurnPage" else "ErrorBudgetBurnTicket" end;

def trim_ws: sub("^\\s+"; "") | sub("\\s+$"; "");
def one_line: trim_ws | gsub("\\s+"; " ");
def pad($n): [range(0; $n)] | map(" ") | join("");
# String -> lines indented by $n spaces (blank lines stay empty).
def indented($n): pad($n) as $p | split("\n") | map(if test("\\S") then $p + . else "" end);
def at_range($r): gsub("\\{\\{range\\}\\}"; $r);

($slo[0]) as $s
| ($s.objective | dec_parse) as $obj
| {n: (100 * pow10($obj.s) - $obj.n), s: ($obj.s + 2)} as $budget
| ($s.window | window_seconds) as $win_s
| ([{key: "service", value: $s.service}] + (($s.labels // {}) | to_entries | sort_by(.key))) as $labels
| ("{" + ($labels | map("\(.key)=\"\(.value)\"") | join(",")) + "}") as $selector
| ({n: (100 * pow10($obj.s) - $obj.n), s: $obj.s} | dec_str) as $budget_pct
| ({n: (($win_s / 60) * $budget.n), s: $budget.s} | dec_str) as $budget_min
| (($win_s * $budget.n) / pow10($budget.s) | floor) as $budget_s
| ({n: round_div(pow10($budget.s) * 10; $budget.n), s: 1} | dec_str) as $max_burn
| [windows[]
   | . as $w
   | ($w.burn | dec_parse) as $b
   | dec_mul($b; $budget) as $t
   | . + {
       burn_dec: $b,
       threshold: ($t | dec_str),
       # The threshold is a ratio of bad events, so it can never exceed 1.
       possible: ($t.n < pow10($t.s)),
       consumed: pct_str($b.n * $w.long_s; pow10($b.s) * $win_s),
       exhaustion: (($win_s * pow10($b.s) / $b.n) | floor | human_duration),
       detection: (round_div($t.n * $w.long_s; pow10($t.s)) | human_duration),
       # One bad event alone exceeds the threshold below this many events per long window.
       min_events: ((pow10($t.s) + $t.n - 1) / $t.n | floor)
     }] as $wins
| ($wins | map(select(.possible | not))) as $impossible
| ($wins | map(select(.severity == "page"))) as $page
| ($wins | map(select(.severity == "ticket"))) as $ticket
| "\($s.objective)% over \($s.window)" as $slo_text
| def cond($w):
    "slo:sli_error:ratio_rate\($w.long)\($selector) > \($w.threshold)",
    "and",
    "slo:sli_error:ratio_rate\($w.short)\($selector) > \($w.threshold)";
  def alert_rule($sev; $ws; $summary; $description):
    "      - alert: \(alert_name($sev))",
    "        expr: |",
    ($ws | to_entries[]
      | (if .key > 0 then "          or" else empty end),
        "          (",
        (cond(.value) | "            " + .),
        "          )"),
    "        labels:",
    "          severity: \"\($sev)\"",
    ($labels[] | "          \(.key): \"\(.value)\""),
    "        annotations:",
    "          summary: \"\($summary)\"",
    "          description: \"\($description)\"";
  def describe($ws):
    ($ws | to_entries
     | map(.value as $w | "\($w.burn)x over \($w.long) and \($w.short) (\($w.consumed)%\(if .key == 0 then " of the budget" else "" end))")
     | join(" or "));
  ([
    "# Prometheus rules for the \($s.service) SLO: \($slo_text) (error budget \($budget_pct)%, \($budget_min) minutes).",
    "# Generated by slo-burn-rate.sh (sre-agent-skills). Multi-window, multi-burn-rate alerts",
    "# from the Google SRE Workbook, \"Alerting on SLOs\" (budget spent when each condition fires):",
    "#   page:   \(describe($page))",
    "#   ticket: \(describe($ticket))",
    "# Validate before loading: promtool check rules <this file>",
    "groups:",
    "  - name: \"slo-\($s.service)\"",
    "    rules:",
    (ranges[] as $r
      | "      - record: slo:sli_error:ratio_rate\($r)",
        "        expr: |",
        (("(" + ($s.errors | trim_ws | at_range($r)) + ")") | indented(10)[]),
        "          /",
        (("(" + ($s.total | trim_ws | at_range($r)) + ")") | indented(10)[]),
        "        labels:",
        ($labels[] | "          \(.key): \"\(.value)\"")),
    alert_rule("page"; $page;
      "\($s.service) is burning its error budget fast";
      "The \($s.service) SLO (\($slo_text)) is burning error budget too fast: above \(describe($page)). At \($page[0].burn)x the whole budget lasts \($page[0].exhaustion)."),
    alert_rule("ticket"; $ticket;
      "\($s.service) is burning its error budget";
      "The \($s.service) SLO (\($slo_text)) is burning error budget faster than it can sustain: above \(describe($ticket)). At \($ticket[0].burn)x the whole budget lasts \($ticket[0].exhaustion).")
  ] | join("\n")) as $yaml
| {
    title: "SLO burn-rate alerts",
    yaml: $yaml,
    warnings: [$impossible[] | "the \(.burn)x condition over \(.long) and \(.short) can never fire at \($slo_text): its threshold \(.threshold) is above 1 (every event failing)"],
    findings: (
      [finding("slo.error_budget"; "info"; "slo/\($s.service)";
         "Error budget: \($budget_pct)% of events, or \($budget_min) minutes of total outage per \($s.window)";
         ["Objective: \($s.objective)% of events are good over a rolling \($s.window) window",
          "Error budget: \($budget | dec_str) of events (\($budget_pct)%)",
          "As downtime: \($budget_min) minutes per \($s.window); a total outage (a \($max_burn)x burn) uses it up in \($budget_s | human_duration)",
          "Bad events: \($s.errors | one_line)",
          "All events: \($s.total | one_line)",
          "Static labels on every rule: \($labels | map("\(.key)=\(.value)") | join(", "))"];
         ["Check that the SLI counts what users experience (references/choosing-slis.md).",
          "Print the rules without --explain, save them to a file, then run: promtool check rules <file>"];
         null)]
      + [$wins[]
         | . as $w
         | finding("slo.\($w.id)"; "info"; "slo/\($s.service) alert/\(alert_name($w.severity)) \($w.long)/\($w.short)";
             (if $w.severity == "page" then "Page" else "Ticket" end)
             + ": \($w.burn)x burn over \($w.long) and \($w.short) "
             + (if $w.possible then "fires after \($w.consumed)% of the budget is spent" else "can never fire at this objective" end);
             ["Condition: slo:sli_error:ratio_rate\($w.long) > \($w.threshold) and slo:sli_error:ratio_rate\($w.short) > \($w.threshold) (\($w.burn) x \($budget | dec_str))",
              (if $w.possible then
                 "Budget spent when it fires: \($w.consumed)% (\($w.burn) x \($w.long) / \($s.window)), for any constant error rate above the threshold",
                 "Time to exhaustion at \($w.burn)x: \($w.exhaustion) (\($s.window) / \($w.burn))",
                 "Detection time at 100% errors: \($w.detection) (\($w.threshold) x \($w.long)), plus scrape and rule-evaluation delay",
                 "Reset time: stops firing about \($w.short) after the errors stop (the short window)",
                 "Low traffic: below \($w.min_events) events per \($w.long), one bad event alone exceeds the threshold"
               else
                 "Threshold \($w.threshold) is above 1: even a total outage (100% errors) cannot reach it"
               end)];
             [];
             null)]
      + (if ($impossible | length) > 0 then
           [finding("slo.alert_cannot_fire"; "high"; "slo/\($s.service)";
              "\($impossible | length) of 4 burn-rate conditions can never fire at a \($s.objective)% objective";
              ([$impossible[] | "\(.burn)x over \(.long)/\(.short): threshold \(.threshold) > 1"]
               + ["Maximum possible burn rate (every event failing): \($max_burn)x"]);
              ["The workbook's burn rates assume objectives around 99.9% (see \"Extreme Availability Goals\" in the chapter); at this objective even a total outage cannot reach these thresholds.",
               "Proposed (HUMAN-RUN): lower the burn rates of the impossible conditions in the generated file (keep threshold = burn rate x \($budget | dec_str) below 1, for example by spending the same budget share over a longer window), or agree a different objective with the service's stakeholders. Blast radius: only these alert rules. Rollback: restore the previous rules file."];
              null)]
         else [] end)
    ),
    notes: (
      ["Parameters from the Google SRE Workbook, \"Alerting on SLOs\" (multiwindow, multi-burn-rate alerts): page at 14.4x over 1h and 5m or 6x over 6h and 30m; ticket at 3x over 1d and 2h or 1x over 3d and 6h. Threshold = burn rate x (1 - objective)."]
      + (if $win_s != 2592000 then
           ["The workbook derived these burn rates for a 30-day window. Over \($s.window) they spend \($wins | map("\(.consumed)%") | join(", ")) of the budget before firing (30d: 2%, 5%, 10%, 10%). Keep them, or scale each burn rate by \($s.window)/30d to keep the workbook's percentages."]
         else [] end)
      + ["The 5m recording rule needs a scrape interval of 75s or less (a rate() range of at least 4 scrapes).",
         "Route severity=\"page\" to the pager and severity=\"ticket\" to a ticket queue, and inhibit the ticket alert while the page alert fires for the same service (references/why-multiple-windows.md).",
         "--explain does not check the PromQL; without --explain the script validates the generated rules with promtool check rules when promtool is installed."]
    )
  }
