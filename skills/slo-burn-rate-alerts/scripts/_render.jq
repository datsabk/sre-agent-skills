# _render.jq - render a report (common schema) as Markdown.
# Canonical copy: lib/_render.jq (synced into skills/*/scripts/ by `make sync`).
# Usage: jq -r -L <scripts dir> 'include "_render"; render_markdown' report.json

def _sev_rank: {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}[.] // 5;
def _cell: tostring | gsub("\\|"; "\\|") | gsub("\n"; " ");

def render_markdown:
  . as $r
  | (($r.findings // []) | sort_by((.severity | _sev_rank), .object, .id)) as $f
  | ($f | map(select(.severity != "info")) | length) as $n
  | [
      "## \($r.title)",
      "",
      "Context: `\($r.context)` · Scope: \($r.scope) · Generated: \($r.generated_at)" + (if $r.replay then " · Replay of a saved capture" else "" end),
      "",
      (if ($f | length) == 0 then "**No problems found.**"
       else
         (if $n == 0 then "**No problems found** (informational items only)." else "**\($n) problem(s) found.**" end),
         "",
         "| # | Severity | Object | Finding |",
         "|---|---|---|---|",
         ($f | to_entries[] | "| \(.key + 1) | \(.value.severity) | \(.value.object | _cell) | \(.value.title | _cell) |")
       end),
      ($f | to_entries[] | .key as $i | .value
        | "",
          "### \($i + 1). \(.title)",
          "",
          "- **Severity:** \(.severity)",
          "- **Object:** `\(.object)`",
          "- **Finding id:** `\(.id)`",
          (if ((.evidence // []) | length) > 0 then "", "Evidence:", "", (.evidence[] | "- \(.)") else empty end),
          (if .excerpt then "", "Log excerpt (redacted):", "", "```text", .excerpt, "```" else empty end),
          (if ((.next_steps // []) | length) > 0 then "", "Next steps (read-only unless marked HUMAN-RUN):", "", (.next_steps[] | "- \(.)") else empty end),
          (if .route_to then "", "Related skill: `\(.route_to)`" else empty end)
      ),
      (if (($r.notes // []) | length) > 0 then "", "### Notes", "", ($r.notes[] | "- \(.)") else empty end),
      (if (($r.gaps // []) | length) > 0 then "", "### Data gaps", "", ($r.gaps[] | "- \(.)") else empty end)
    ]
  | join("\n");
