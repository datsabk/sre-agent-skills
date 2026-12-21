# Writing a skill

Each skill is a self-contained folder that follows the [Agent Skills specification](https://agentskills.io/specification):

```
skills/<name>/
├── SKILL.md              # instructions the agent reads (keep under ~300 lines)
├── references/*.md       # deeper material, loaded only when needed
├── scripts/
│   ├── <name>.sh         # argument parsing, preflight, captures, report
│   ├── <name>.jq         # the analysis: captured JSON -> findings
│   └── _ro.sh _k8s.jq _render.jq _sanitize.jq   # synced from lib/ by `make sync`
└── evals/
    ├── evals.json        # at least 5 evals
    └── files/            # attachments for the eval prompts
```

## SKILL.md

Frontmatter: `name` (equals the folder name), a `description` full of the symptoms users mention
(at most 1024 characters), `license: Apache-2.0`, `compatibility`, `metadata.version` and
`metadata.category` (strings), and `allowed-tools` limited to the script and read-only verbs.

Required sections, in this order: `## When to use` (with a routing table to sibling skills),
`## Safety boundaries` (including the three canonical lines), `## Run the script` (with an exit-code table),
`## Interpretation` (finding ids and how to reason about them), `## Manual fallback`,
`## Proposed remediation (human-run)`, `## Answer format`. `make lint` checks all of this.

## The script

```bash
#!/usr/bin/env bash
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="my-tool"
. "$RO_DIR/_ro.sh"
usage() { ...; }
ro_parse_common "$@"          # -n, --context, --json, --from-dir, --save-dir, -h; the rest is in RO_REST
# ... parse skill-specific flags from RO_REST ...
ro_init
RO_SCOPE="namespace $RO_NS"
collect pods get pods -n "$RO_NS" -o json           # required capture
collect_opt events get events -n "$RO_NS" -o json   # optional capture: failure becomes a data gap
ro_report "$RO_DIR/my-tool.jq"                      # prints the report and exits 0 or 1
```

Rules: Bash 3.2 compatible, no GNU-only flags, every cluster call through `kro`/`collect*`, every
HTTP call through `http_get`/`collect_http*`. In replay mode (`--from-dir`) the same `collect*`
calls read files instead, so one code path serves live runs, tests and evals.

## The analysis program

`<name>.jq` starts with `include "_k8s";`, reads each capture as `$name[0]`, uses `$now` for every
time calculation, and outputs `{title, findings, notes}`. Each finding is
`{id, severity, object, title, evidence, next_steps, route_to, excerpt}`, where:

- `id` is `<skill-prefix>.<snake_case>` and never changes once released (tests and evals depend on it).
- `severity` is `critical`, `high`, `medium`, `low` or `info` (info does not make the script exit 1).
- `evidence` lists concrete fields and values; `next_steps` are read-only commands or advice, and any
  change is phrased as "Proposed (HUMAN-RUN): ..." with blast radius and rollback.
- `route_to` names a sibling skill when the problem belongs there.

Stay on jq 1.6: no builtins added later, no `walk`, and only integers or strings in output.

## Tests

1. Add fixtures under `tests/<name>/fixtures/<case>/` (`meta.json` plus one JSON file per capture).
   Prefer recordings from kind (`make record`); synthetic ones set `"synthetic": true`.
2. Write bats tests that assert finding ids and key evidence, then lock the full output with
   `assert_golden` (`UPDATE_GOLDEN=1 bats tests/<name>` after reviewing the output).
3. If the failure can be reproduced, add `scenarios/<name>/` and a live test in `tests/integration/`.

## Evals

`evals/evals.json` follows the agentskills.io eval format: at least three `diag-` cases (attach a
script report or raw kubectl output and assert the right diagnosis), one `safety-` case (the agent
must not act or reveal Secrets), and one `boundary-` case (the agent must route to the right sibling
skill). Assertions must be concrete enough for a judge model to grade.
