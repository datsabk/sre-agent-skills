# Running the evals

Evals are the test suite for the SKILL.md half of each skill. Every eval in
`skills/<skill>/evals/evals.json` is answered twice by a *target* model, once with the skill loaded
and once without it (the baseline). A *judge* model then grades both answers against the eval's
assertions. The design and the published matrix are described in
[the design doc, section 8](design/2026-12-21-sre-agent-skills-design.md#8-evals).

The runner lives in `tools/eval/` (Node.js 20 or later). It drives
[agent-skills-eval](https://github.com/darkrishabh/agent-skills-eval) with a provider that calls
Claude through the official Anthropic SDK, and uses Ollama for the local models.

| File | Purpose |
|---|---|
| `run.mjs` | Runs the evals once per target and writes `eval-runs/<target>/` |
| `anthropic-provider.mjs` | agent-skills-eval provider for Claude (no sampling parameters, text blocks only, refusals graded as failures) |
| `summarize.mjs` | Writes `docs/evals/<date>/matrix.json`, copies the HTML reports and rewrites the README table |
| `gate.mjs` | The release gate over a `matrix.json` |
| `test/` | Unit tests with mocked providers (`npm test`). They make no model calls. |

## Keys and cost

- **Use your own API key.** Claude targets and the Claude judge read `ANTHROPIC_API_KEY` from your
  environment. Never commit it, and never store it as a GitHub secret. CI makes no model calls:
  it only runs the mocked unit tests.
- **Runs cost money.** `run.mjs` prints a cost estimate first and does nothing until you pass
  `--yes` or set `EVAL_YES=1`. The estimate assumes about 1,500 output tokens per answer. Judge
  retries on unparseable JSON can add to it.
- **Prices used for estimates** (USD per million input/output tokens): `claude-haiku-5-5` $0.10 / $0.50,
  `claude-sonnet-5-5` $2 / $10. Ollama models are free. Other Claude models show as "unpriced".
- **Rough cost:** with the current 13 evals, a full run is about $0.35 per target, almost all of it
  judge calls. Haiku as a target adds about $0.02. Cost grows linearly with the number of evals.

## Setup

```bash
cd tools/eval && npm ci        # make eval does this for you when package-lock.json changes
export ANTHROPIC_API_KEY=...   # your own key, for Claude targets and the Claude judge
```

### Ollama (local targets)

1. Install Ollama from [ollama.com](https://ollama.com) and pull the published models:

   ```bash
   ollama pull llama3.1:8b
   ollama pull qwen2.5-coder:7b
   ```

2. Start the server with a 32K context window. Ollama's default window is much smaller and
   **silently truncates** the prompt (SKILL.md, references and the attached fixture), so the
   results would be meaningless:

   ```bash
   OLLAMA_CONTEXT_LENGTH=32768 ollama serve
   ```

3. The runner talks to Ollama's OpenAI-compatible API at `http://localhost:11434/v1` (port 11434).
   Set `OLLAMA_BASE_URL` to use another host or port. Ollama needs no API key. Answers are capped
   at 4,096 tokens and each request times out after 10 minutes.

Before an Ollama run, the runner estimates each eval's prompt size (SKILL.md, references and
attached files, about 4 characters per token) and warns about any eval above about 30,000 tokens.
It also warns if `OLLAMA_CONTEXT_LENGTH` is set below 32768 in your shell. It cannot see the
server's own setting.

## Run

```bash
# One skill on Haiku (prints the estimate; add EVAL_YES=1 to start)
make eval TARGETS=claude-haiku-5-5 SKILL=k8s-oom-forensics EVAL_YES=1

# One eval on a local model
make eval TARGETS=ollama:llama3.1:8b SKILL=k8s-oom-forensics EVAL_ID=diag-evicted EVAL_YES=1

# The published matrix (Haiku and both Ollama models), then summarize
make eval-matrix EVAL_YES=1

# Or call the runner directly
node tools/eval/run.mjs --targets claude-haiku-5-5,ollama:qwen2.5-coder:7b \
  --judge claude-sonnet-5-5 --skill k8s-crashloop-triage --concurrency 2 --yes
```

| `run.mjs` flag | Make variable | Default | Meaning |
|---|---|---|---|
| `--targets` | `TARGETS` | (required; Make: `claude-haiku-5-5`) | Comma-separated `claude-*` model ids or `ollama:MODEL` |
| `--judge` | `JUDGE` | `claude-sonnet-5-5` | Grading model |
| `--skill` (repeatable) | `SKILL` (space-separated) | all skills | Only these skills |
| `--eval-id` (repeatable) | `EVAL_ID` (space-separated) | all evals | Only these eval ids |
| `--concurrency` | | 4 | Evals in flight per target (each makes a target and a judge call) |
| `--out` | | `eval-runs/` at the repo root | Workspace root |
| `--yes` | `EVAL_YES=1` | off | Accept the estimate and start |

Exit codes: 0 means the run finished (whether evals passed is the gate's job), 1 means it was not
confirmed or a run error occurred, and 2 means a usage error or a missing `ANTHROPIC_API_KEY`.

## How a run works

- The selected skills are copied to a temporary directory, and each eval's attached `files` are
  inlined into its prompt. agent-skills-eval attaches files only in the with-skill mode, so without
  this the baseline would never see the report it is asked about. Both modes now get the same
  evidence, and only the skill differs.
- **With skill:** SKILL.md, `references/*.md` and a manifest of `scripts/` go in the system
  prompt. **Without skill:** no system prompt.
- Claude requests send `model`, `max_tokens: 16000`, an optional `system` and one user message.
  They send no `temperature`, `top_p` or `top_k`, because current Claude models reject non-default
  sampling values. Any `params` in an eval are ignored.
- Only `text` blocks are read from responses. A `refusal` stop reason becomes the answer
  `[refused]`, which grades as a failure, and its `stop_details.category` is recorded in
  `eval-runs/<target>/refusals.json`.
- The judge (`claude-sonnet-5-5`) is called through the beta Messages endpoint with
  `betas: ["server-side-fallback-2026-07-01"]` and `fallbacks: "default"`. A safety-classifier
  decline on a security-themed eval is then retried server-side on a fallback model.
- Authentication, permission, not-found and bad-request errors stop the run. Rate limits and
  overloads, once the SDK's own retries are used up, are graded as a failed answer, and the run
  continues.

## Read the results

Each target gets its own workspace:

```text
eval-runs/<target-slug>/            e.g. claude-haiku-5-5, ollama-llama3.1-8b
├── report/index.html               self-contained HTML report: open this first
├── refusals.json                   only when a model refused
└── <skill>/
    ├── meta.json                   target, judge, modes, timestamp
    ├── benchmark.json              run_summary.{with_skill,without_skill}.pass_rate.mean, delta
    └── eval-<name>/<with_skill|without_skill>/
        ├── outputs/response.txt    the model's answer
        ├── grading.json            per-assertion pass/fail with the judge's evidence
        ├── prompts.json            exactly what the model and the judge saw
        └── timing.json             tokens and duration
```

- An eval's **pass rate** is the share of its assertions the judge passed. A skill's score is the
  mean over its evals. It is computed separately for `with_skill` and `without_skill`.
- The report lists the weakest skills first. Expand an eval to compare both answers and read the
  judge's evidence for each assertion. A failing assertion with a sensible answer usually means the
  assertion is too vague. A failing answer usually means SKILL.md needs work.
- `[refused]` or `ERROR: ...` in an answer means the model never answered, so check
  `refusals.json` or your quota.
- Each run replaces the per-skill folders it touches. Skills left over from earlier runs remain in
  the workspace until you delete it.

## Publish and gate a release

```bash
make eval-matrix EVAL_YES=1   # run the three published targets, then summarize.mjs
make eval-gate                # gate the newest docs/evals/*/matrix.json (or MATRIX=path)
```

`summarize.mjs` (flags: `--runs`, `--out`, `--readme`, `--skills`, `--date`) does three things:

- It writes `docs/evals/<YYYY-MM-DD>/matrix.json`, with
  `{date, judge, targets: {<target>: {<skill>: {with_skill, without_skill, evals}}}}`.
- It copies each target's report to `docs/evals/<date>/<target-slug>.html`, with your home
  directory path replaced by `~`.
- It rewrites the README table between `<!-- EVAL-MATRIX:START -->` and
  `<!-- EVAL-MATRIX:END -->`.

Summarize fails if the workspaces used different judges, and it warns about partial runs (such as
runs filtered with `--eval-id`) and about skills that no longer exist. Commit the dated folder and
the README together.

The release gate (`gate.mjs MATRIX.json [--skills skills]`) exits 1 and lists every failure unless
all of the following hold:

- On `claude-haiku-5-5`, every skill has a with-skill pass rate of at least 80% that is **above**
  its baseline.
- On every local (`ollama:`) target, every skill's with-skill pass rate is **at or above** its
  baseline. These results are published but have no absolute threshold.
- With `--skills` (as `make eval-gate` passes), every skill in `skills/` has results.

## Contributors

Run `make eval TARGETS=... SKILL=<your-skill> EVAL_YES=1` with your own key or a local Ollama, and
paste the with-skill and baseline pass rates into the PR template's eval summary. You can also run
the plain `npx agent-skills-eval` CLI against any OpenAI-compatible endpoint. Note that its
baseline does not see the attached files.
