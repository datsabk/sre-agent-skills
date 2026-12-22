# blameless-lint.jq - flag blame, hindsight and missing structure in a postmortem draft.
# Input (from blameless-lint.sh via ro_report): $postmortem (the Markdown text, redacted).
# Output: {title, findings, notes} (common report schema).
include "_k8s";

def required_sections:
  [
    {name: "Summary", re: "\\bsummary\\b|\\btl;?dr\\b"},
    {name: "Impact", re: "\\bimpact\\b"},
    {name: "Timeline", re: "\\btimeline\\b"},
    {name: "Contributing factors", re: "\\bcontributing (factors?|causes?)\\b"},
    {name: "Detection", re: "\\bdetection\\b|\\bhow (it|we|the incident) was (detected|noticed)\\b"},
    {name: "Response", re: "\\bresponse\\b"},
    {name: "Recovery", re: "\\brecovery\\b|\\bresolution\\b|\\bmitigation\\b"},
    {name: "What went well", re: "\\bwent well\\b"},
    {name: "Where we got lucky", re: "\\blucky\\b"},
    {name: "Action items", re: "\\baction items?\\b|\\bfollow[- ]?ups?\\b|\\bcorrective actions?\\b"}
  ];
def roles: ["engineer", "engineers", "operator", "operators", "developer", "developers", "dev", "devs",
            "on-call", "oncall", "on-caller", "sre", "sres", "admin", "admins", "administrator", "reviewer",
            "reviewers", "author", "intern", "contractor", "team", "teams", "person", "someone", "somebody",
            "he", "she", "him", "her", "they", "we", "i", "you"];
def stop_names: ["The", "A", "An", "This", "That", "It", "We", "They", "He", "She", "I", "You", "Our",
                 "Their", "Someone", "Somebody", "Nobody", "Everyone", "There", "Then", "When", "After", "Before"];
def placeholder: ascii_downcase | test("^[-*\\s]*(tbd|todo|tba|\\?+|-+|\\.\\.\\.|<[^>]*>|n/?a)?[.\\s]*$");
def norm_word: ascii_downcase | sub("^@"; "") | sub("['’]s$"; "") | sub("[.,;:!?)]+$"; "");
def clip($n): if length > $n then .[0:$n] + "..." else . end;
def quote: "\"" + (sub("^\\s+"; "") | sub("\\s+$"; "") | clip(160)) + "\"";

# Lines with code blocks, inline code, HTML comments and URLs removed from .text.
def scan_lines:
  split("\n")
  | reduce to_entries[] as $e ({fence: null, comment: false, out: []};
      ($e.value | sub("\r$"; "")) as $l
      | ($e.key + 1) as $n
      | if .fence != null then
          .fence as $f
          | (if ($l | test("^\\s*" + $f)) then .fence = null else . end)
          | .out += [{n: $n, raw: $l, text: ""}]
        elif ($l | test("^\\s*(```|~~~)")) then
          .fence = ($l | capture("^\\s*(?<f>```|~~~)").f)
          | .out += [{n: $n, raw: $l, text: ""}]
        else
          (if .comment then
             (if ($l | contains("-->")) then {t: ($l | sub("^.*?-->"; "")), c: false} else {t: "", c: true} end)
           else {t: $l, c: false} end) as $a
          | ($a.t | gsub("<!--.*?-->"; "")) as $t
          | (if ($a.c | not) and ($t | contains("<!--")) then {t: ($t | sub("<!--.*$"; "")), c: true} else {t: $t, c: $a.c} end) as $b
          | .comment = $b.c
          | .out += [{n: $n, raw: $l, text: ($b.t | gsub("`[^`]*`"; "") | gsub("https?://[^\\s)>\\]]+"; ""))}]
        end)
  | .out
  | map(. + {heading: ((.text | capture("^(?<h>#{1,6})\\s+(?<t>.*?)\\s*#*\\s*$") | {level: (.h | length), title: (.t // "")})
                       // (.text | capture("^\\s*(\\*\\*|__)(?<t>[^*_]+?)(\\*\\*|__):?\\s*$") | {level: 7, title: .t})
                       // null)});

($postmortem[0] // "" | tostring | scan_lines) as $lines
| ($lines | map(select(.heading != null))) as $headings
# Each required section: its heading and content lines (until a heading of the same or higher level).
| [required_sections[] | . as $r
   | ($lines | to_entries | map(select(.value.heading != null and (.value.heading.title | ascii_downcase | test($r.re))))) as $hits
   | if ($hits | length) == 0 then {name: $r.name, found: false, lines: []}
     else ($hits[0].key) as $i | ($hits[0].value.heading.level) as $lv
       | ([$lines[($i + 1):] | to_entries[] | select(.value.heading != null and .value.heading.level <= $lv) | .key] | first // null) as $stop
       | {name: $r.name, found: true, heading_line: $hits[0].value.n,
          lines: ($lines[($i + 1):] | if $stop == null then . else .[0:$stop] end | map(select(.heading == null and (.text | test("\\S")))))}
     end] as $sections
| def section($name): ($sections | map(select(.name == $name)) | first);

# ---- action items (table rows or list items) ----
  (section("Action items").lines) as $ai_lines
  | ($ai_lines | map(select(.text | test("^\\s*\\|")))) as $table
  | (if ($table | length) >= 2 then
       ($table | map(.text | sub("^\\s*\\|"; "") | sub("\\|\\s*$"; "") | split("|") | map(sub("^\\s+"; "") | sub("\\s+$"; "")))) as $rows
       | ($rows[0] | map(ascii_downcase)) as $hdr
       | def col($re): ($hdr | to_entries | map(select(.value | test($re))) | first | .key) // null;
         (col("action|item|task|description|what")) as $c_act
         | (col("owner|assignee|who|dri")) as $c_own
         | (col("priority|prio|^p$|severity")) as $c_pri
         | (col("due|deadline|eta|target|date|when")) as $c_due
         | [$rows[1:][] | select(all(.[]; test("^:?-+:?$")) | not)
            | . as $r
            | def cell($c): if $c == null then "" else ($r[$c] // "") end;
              {text: cell($c_act // 0), owner: (cell($c_own) | if placeholder then null else . end),
               priority: (cell($c_pri) | if placeholder then null else . end),
               due: (cell($c_due) | if placeholder then null else . end)}]
     else
       ([$ai_lines[] | select(.text | test("^\\s*([-*+]|[0-9]+[.)])\\s+")) | .text | capture("^(?<i>\\s*)").i | length] | min // 0) as $ind
       | reduce $ai_lines[] as $l ([];
           if ($l.text | test("^\\s*([-*+]|[0-9]+[.)])\\s+")) and (($l.text | capture("^(?<i>\\s*)").i | length) == $ind) then
             . + [$l.text | sub("^\\s*([-*+]|[0-9]+[.)])\\s+(\\[[ xX]\\]\\s*)?"; "")]
           elif length > 0 then .[length - 1] += " " + ($l.text | sub("^\\s+"; ""))
           else . end)
       | map(. as $t
           | {text: $t,
              owner: ((($t | capture("(?i)\\b(owner|assignee|dri|assigned to)\\s*[:=]?\\s*(?<v>@?[\\w.-]+)") | .v) // ($t | capture("(?<v>@[\\w.-]+)") | .v) // null)
                      | if . == null or placeholder then null else . end),
              priority: ((($t | capture("(?i)\\b(?<v>p[0-4])\\b") | .v) // ($t | capture("(?i)\\bpriority\\s*[:=]?\\s*(?<v>\\w+)") | .v) // null)
                         | if . == null or placeholder then null else . end),
              due: ((($t | capture("(?i)\\b(due|deadline|eta|by|target)\\b\\s*(date)?\\s*[:=]?\\s*(?<v>[0-9]{4}-[0-9]{2}-[0-9]{2}|q[1-4]( [0-9]{4})?|tbd)") | .v)
                     // ($t | capture("(?<v>\\b[0-9]{4}-[0-9]{2}-[0-9]{2}\\b)") | .v) // null)
                    | if . == null or placeholder then null else . end)})
     end) as $items
| ($items | map(select(.text | placeholder | not))) as $items

# ---- people named in the document (owners, authors, incident roles, @handles) ----
| ([$items[] | .owner | select(. != null) | norm_word]
   + [$lines[] | .text | capture("(?i)^\\s*[-*]?\\s*\\**(authors?|written by|incident commander|ic|on-call|responders?)\\**\\s*:\\s*(?<v>.+)$") | .v
      | split(",")[] | split(" and ")[] | sub("^\\s+"; "") | split(" ")[0] | norm_word]
   + [$lines[] | .text | match("@[A-Za-z0-9][\\w.-]*"; "g") | .string | norm_word]
   | map(select(. != "" and . != "tbd" and . != "none")) | unique) as $people
| def personish: (norm_word) as $w | (roles | index($w)) != null or ($people | index($w)) != null;
  def named: . as $w | test("^@") or (test("^[A-Z][a-z]+$") and ((stop_names | index($w)) == null));
  def pronoun: norm_word as $w | (["i", "we", "you", "they"] | index($w)) != null;
  ($lines | map(select(.text | test("\\S")))) as $text_lines

# ---- line checks ----
| [$text_lines[] | . as $l
   | ($l.text) as $t
   | ([$t | match("(?i)(?<s>[@\\w'’.-]+)\\s+(?:(?:also|then|again|still|never|initially|simply|just)\\s+)?(?<p>failed to|should have|should've|shouldn't have|should not have|forgot to|neglected to|didn't bother to)\\b"; "g")
        | {s: (.captures[0].string), p: (.captures[1].string | ascii_downcase)} | select(.s | personish) | .p]) as $person_phrases
   | ([$t | match("(?i)\\b(careless(ly|ness)?|human error|operator error|negligen(t|ce)|sloppy|incompeten(t|ce)|should have known better)\\b"; "g") | .string | ascii_downcase]) as $inherent
   | ([$t | match("(?i)\\b(obviously|simply)\\b|\\bjust\\b(?![\\s-]+(in[\\s-]+time|before|after|as|under|over|now)\\b)"; "g") | .string | ascii_downcase]
      + (if ($person_phrases | length) == 0 then [$t | match("(?i)\\bshould(?: have|'ve)\\b"; "g") | .string | ascii_downcase] else [] end)) as $hindsight
   | ([$t | match("(?i)\\b(?:caused by|due to|because(?: of)?|the fault of|blamed? on|triggered by|attributed to|root cause (?:was|is|:))\\s+(?<w1>[@\\w'’.-]+)(?:\\s+(?<w2>[@\\w'’.-]+))?(?:\\s+(?<w3>[@\\w'’.-]+))?"; "g")
        | [.captures[] | select(.name != null and .string != null) | .string] | select(any(.[]; personish and (pronoun | not))) | .[0]]
      + [$t | match("(?i)(?<w>[@\\w'’.-]+)\\s+(?:was|were|is)\\s+(?:responsible for|to blame|at fault)\\b"; "g") | .captures[0].string | select(personish and (pronoun | not))]
      + [$t | match("(?<w>@[\\w.-]+|\\b[A-Za-z]+)\\s+(?:accidentally|mistakenly|carelessly|negligently)\\b"; "g") | .captures[0].string | select(named or personish)]
      + [$t | match("(?<w>@[\\w.-]+|\\b[A-Za-z]+)['’]s\\s+(?:mistake|error|fault|carelessness|negligence|oversight)\\b"; "g") | .captures[0].string | select(named or personish)]) as $causes
   | {n: $l.n, raw: $l.raw, blame: ($person_phrases + $inherent), hindsight: $hindsight, causes: $causes,
      root: ($t | test("(?i)\\b(the|a|one|single|primary|main)\\s+root\\s+cause\\b(?!s)|\\broot\\s+cause\\s*(was|is|:)") or (($l.heading.title // "") | test("(?i)^root cause$"))),
      zones: ([$t | match("\\b(UTC|GMT)\\b(?!\\s?[+-][0-9])|\\b(PST|PDT|PT|EST|EDT|ET|CST|CDT|MST|MDT|CET|CEST|EET|EEST|BST|IST|JST|KST|AEST|AEDT|SGT|HKT)\\b"; "g") | .string | if . == "GMT" then "UTC" else . end]
              + [$t | match("[0-9]{2}:[0-9]{2}(:[0-9]{2})?(\\.[0-9]+)?Z\\b"; "g") | "UTC"]
              + [$t | match("(?:T[0-9]{2}:[0-9]{2}(?::[0-9]{2})?(?:\\.[0-9]+)?(?=[+-][0-9]{2}:?[0-9]{2}\\b)|\\b(?:UTC|GMT)(?=[+-][0-9]))(?<sg>[+-])(?<h>[0-9]{1,2})(?::?(?<m>[0-9]{2}))?\\b"; "g")
                  | (.captures | map({key: .name, value: .string}) | from_entries) as $o
                  | ((($o.h | tonumber) * 60 + (($o.m // "0") | tonumber))) as $mins
                  | if $mins == 0 then "UTC" else "UTC\($o.sg)\(($o.h | tonumber) | if . < 10 then "0\(.)" else tostring end):\($o.m // "00")" end]
              | unique)}] as $checks
| ($checks | map(select((.zones | length) > 0))) as $zone_lines
| ([$zone_lines[].zones[]] | unique) as $zones
| (section("Timeline")) as $tl
| ($tl.lines | map(select(.text | test("\\b[0-9]{1,2}:[0-9]{2}\\b")))) as $tl_times
| (section("Impact")) as $impact
| ($impact.lines | map(.text) | join(" ")) as $impact_text
| def evidence_lines($sel): [$checks[] | select($sel) | "Line \(.n): \(.raw | quote)"] | .[0:5];
  def occurrences($field): [$checks[] | . as $c | $c[$field][] | {phrase: ., n: $c.n, raw: $c.raw}] | group_by(.phrase);
  def advice($p):
    if ($p | test("fail")) then "Describe what happened and why it made sense at the time (\"the dashboard did not show the queue depth, so the deploy continued\"), not what a person failed to do."
    elif ($p | test("should")) then "Replace the counterfactual with what the system allowed: \"the pipeline allowed a deploy without a canary\" instead of \"they should have used a canary\"."
    elif ($p | test("forgot|neglected|bother")) then "Ask what would have made the step hard to miss: a checklist item, an automated check, a safer default."
    elif ($p | test("human error|operator error")) then "\"Human error\" is where the analysis starts: which tool, interface or process made the error easy and recovery hard?"
    else "Remove the judgment; describe the action and the conditions that made it likely (time pressure, unclear runbook, missing guardrail)."
    end;
  {
    title: "Blameless postmortem lint",
    findings: (
      [occurrences("blame")[] | . as $g
       | finding("postmortem.blame_language"; "medium"; "line \($g[0].n)";
           "Blame language: \"\($g[0].phrase)\" (\($g | length)x)";
           [$g[0:5][] | "Line \(.n): \(.raw | quote)"]; [advice($g[0].phrase)]; null)]
      + [occurrences("hindsight")[] | . as $g
         | finding("postmortem.hindsight_language"; "low"; "line \($g[0].n)";
             "Hindsight or minimizing word: \"\($g[0].phrase)\" (\($g | length)x)";
             [$g[0:5][] | "Line \(.n): \(.raw | quote)"];
             [if ($g[0].phrase | test("should")) then advice("should") else "Delete \"just\", \"simply\" and \"obviously\": they imply the right action was easy to see at the time, which is hindsight." end]; null)]
      + ([$checks[] | select((.causes | length) > 0)] as $c
         | if ($c | length) > 0 then
             [finding("postmortem.person_as_cause"; "high"; "line \($c[0].n)";
                "A person is named as the cause (\($c | length) line(s))";
                [$c[0:5][] | "Line \(.n): \(.raw | quote) (names \(.causes | unique | join(", ")))"];
                ["Name the action and the conditions, not the person: \"a config change reached production without review\" instead of \"caused by <name>\". Use roles in the timeline (on-call engineer, incident commander).",
                 "Ask why the action made sense with the information available, and which safeguard was missing."];
                null)]
           else [] end)
      + ([$sections[] | select(.found | not) | .name] as $missing
         | if ($missing | length) > 0 then
             [finding("postmortem.missing_sections"; "medium"; "document";
                "Missing template sections: \($missing | join(", "))";
                ["Missing: \($missing | join(", "))", "Found: \([$sections[] | select(.found) | .name] | join(", ") | if . == "" then "none" else . end)"];
                ["Add the missing sections from assets/postmortem-template.md; write \"None\" in a section that does not apply rather than dropping it."];
                null)]
           else [] end)
      + ([$sections[] | select(.found and ((.lines | map(select(.text | placeholder | not)) | length) == 0))] as $empty
         | if ($empty | length) > 0 then
             [finding("postmortem.empty_sections"; "low"; "document";
                "Sections with no content: \($empty | map(.name) | join(", "))";
                [$empty[] | "\(.name) (heading on line \(.heading_line)) has only placeholders or nothing"];
                ["Fill in each section, or write \"None\" with a sentence on why."];
                null)]
           else [] end)
      + (if $impact.found and (($impact.lines | map(select(.text | placeholder | not)) | length) > 0) and ($impact_text | test("[0-9]") | not) then
           [finding("postmortem.unquantified_impact"; "medium"; "section Impact";
              "Impact is not quantified (no numbers or durations)";
              (["Impact (line \($impact.heading_line)): \($impact_text | quote)"]
               + ([$impact_text | match("(?i)\\b(some|many|several|a few|a number of|a lot of|lots of|most|intermittent(ly)?|briefly|significant(ly)?)\\b"; "g") | .string | ascii_downcase] | unique
                  | if length > 0 then ["Vague quantities: \(map("\"\(.)\"") | join(", "))"] else [] end));
              ["State the impact with numbers: users or requests affected (count or %), start and end time and duration, error rate, error budget spent, and support tickets or revenue if known."];
              null)]
         else [] end)
      + ([$items | to_entries[] | . as $e
          | [(if $e.value.owner == null then "owner" else empty end), (if $e.value.priority == null then "priority" else empty end), (if $e.value.due == null then "due date" else empty end)] as $miss
          | select(($miss | length) > 0)
          | "Item \($e.key + 1) \($e.value.text | quote): no \($miss | join(", "))"] as $incomplete
         | if ($incomplete | length) > 0 then
             [finding("postmortem.action_item_incomplete"; "medium"; "section Action items";
                "\($incomplete | length) of \($items | length) action items lack an owner, priority or due date";
                $incomplete[0:10];
                ["Give every action item one owner (a person or team), a priority (P0-P3) and a due date, and link the tracking ticket; an item without an owner does not get done."];
                null)]
           else [] end)
      + ([$items[] | select(.text | test("(?i)\\b(be (more )?careful|pay (more )?attention|more vigilant|be (more )?aware|remind (everyone|engineers|the team|people)|re-?train|try harder|don't do (this|that) again)\\b")) | "\(.text | quote)"] as $vague
         | if ($vague | length) > 0 then
             [finding("postmortem.vague_action_item"; "low"; "section Action items";
                "\($vague | length) action item(s) rely on people being more careful";
                $vague[0:5];
                ["Replace them with system changes people can verify: a guardrail, an automated check, an alert, a test, or a runbook step enforced by tooling."];
                null)]
           else [] end)
      + ([$checks[] | select(.root)] as $r
         | if ($r | length) > 0 then
             [finding("postmortem.single_root_cause"; "low"; "line \($r[0].n)";
                "Single \"root cause\" framing";
                [$r[0:5][] | "Line \(.n): \(.raw | quote)"];
                ["List contributing factors instead: the trigger, the latent conditions that let it cause harm, and what slowed detection and recovery (references/contributing-factors.md)."];
                null)]
           else [] end)
      + (if ($zones | length) > 1 then
           [finding("postmortem.mixed_timezones"; "medium"; "document";
              "Times use several timezones: \($zones | join(", "))";
              [$zones[] as $z | ($zone_lines | map(select(.zones | index($z) != null)) | first) | "\($z): line \(.n) \(.raw | quote)"];
              ["Convert every time to UTC and say so once (\"All times UTC\"); mixed zones reorder events and hide gaps."];
              null)]
         elif ($zones | length) == 0 and ($tl_times | length) > 0 then
           [finding("postmortem.timeline_no_timezone"; "low"; "section Timeline";
              "Timeline times have no timezone";
              ["\($tl_times | length) timeline line(s) with times, none with a timezone; first: line \($tl_times[0].n) \($tl_times[0].raw | quote)"];
              ["Write times in UTC and say so in the Timeline heading or first line (\"All times UTC\")."];
              null)]
         else [] end)
    ),
    notes: [
      "Checked \($lines | length) lines (code blocks, inline code and HTML comments skipped); \([$sections[] | select(.found)] | length) of 10 template sections found; \($items | length) action items.",
      "Heuristic checks: review each flagged line in context. The goal is a document that explains how the system let the incident happen, not who to blame."
    ]
  }
