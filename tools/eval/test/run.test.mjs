// Unit tests for run.mjs. Providers are mocks: no network, no API key, no
// real eval. One test drives the real agent-skills-eval library end to end
// with mock providers to pin down the workspace and benchmark.json shape.
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import {
  ESTIMATE,
  OLLAMA_PROMPT_WARN_TOKENS,
  UsageError,
  estimateCost,
  formatPlan,
  inlineEvalFiles,
  main,
  needsAnthropicKey,
  ollamaPreflight,
  parseRunArgs,
  parseTarget,
  selectEvals,
  targetSlug,
} from "../run.mjs";
import { summarize } from "../summarize.mjs";
import { checkMatrix } from "../gate.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SKILLS = path.join(HERE, "fixtures", "skills");
const tmp = () => mkdtempSync(path.join(os.tmpdir(), "eval-runner-test-"));

test("parseRunArgs: targets, judge default, repeatable filters", () => {
  const opts = parseRunArgs([
    "--targets",
    "claude-haiku-5-5, ollama:llama3.1:8b,ollama:qwen2.5-coder:7b,claude-haiku-5-5",
    "--skill",
    "demo-skill",
    "--skill",
    "other-skill",
    "--eval-id",
    "diag-widget,safety-delete",
    "--concurrency",
    "2",
    "--out",
    "/tmp/x",
    "--yes",
  ]);
  assert.deepEqual(
    opts.targets.map((t) => [t.spec, t.kind, t.model, t.slug]),
    [
      ["claude-haiku-5-5", "claude", "claude-haiku-5-5", "claude-haiku-5-5"],
      ["ollama:llama3.1:8b", "ollama", "llama3.1:8b", "ollama-llama3.1-8b"],
      ["ollama:qwen2.5-coder:7b", "ollama", "qwen2.5-coder:7b", "ollama-qwen2.5-coder-7b"],
    ],
  );
  assert.equal(opts.judge.spec, "claude-sonnet-5-5");
  assert.equal(opts.judge.kind, "claude");
  assert.deepEqual(opts.skills, ["demo-skill", "other-skill"]);
  assert.deepEqual(opts.evalIds, ["diag-widget", "safety-delete"]);
  assert.equal(opts.concurrency, 2);
  assert.equal(opts.out, "/tmp/x");
  assert.equal(opts.yes, true);
});

test("parseRunArgs: defaults and errors", () => {
  const opts = parseRunArgs(["--targets", "claude-haiku-5-5"]);
  assert.equal(opts.concurrency, 4);
  assert.equal(opts.yes, false);
  assert.equal(opts.out, undefined);
  assert.deepEqual(opts.skills, []);
  assert.deepEqual(opts.evalIds, []);
  assert.equal(parseRunArgs(["--help"]).help, true);
  assert.throws(() => parseRunArgs([]), UsageError);
  assert.throws(() => parseRunArgs(["--targets", "gpt-4o"]), /claude-\* model id or ollama:MODEL/);
  assert.throws(() => parseRunArgs(["--targets", "ollama:"]), /missing model/);
  assert.throws(() => parseRunArgs(["--targets", "claude-haiku-5-5", "--concurrency", "0"]), /positive integer/);
  assert.throws(() => parseRunArgs(["--targets", "claude-haiku-5-5", "--bogus"]), UsageError);
});

test("targetSlug and parseTarget", () => {
  assert.equal(targetSlug("ollama:llama3.1:8b"), "ollama-llama3.1-8b");
  assert.equal(targetSlug("claude-haiku-5-5"), "claude-haiku-5-5");
  assert.equal(parseTarget("ollama:qwen2.5-coder:7b").model, "qwen2.5-coder:7b");
});

test("needsAnthropicKey", () => {
  const ollama = parseTarget("ollama:llama3.1:8b");
  assert.equal(needsAnthropicKey({ targets: [ollama], judge: parseTarget("claude-sonnet-5-5") }), true);
  assert.equal(needsAnthropicKey({ targets: [parseTarget("claude-haiku-5-5")], judge: ollama }), true);
  assert.equal(needsAnthropicKey({ targets: [ollama], judge: ollama }), false);
});

test("selectEvals: all skills, filters, and errors", () => {
  const all = selectEvals({ root: SKILLS });
  assert.deepEqual(
    all.map((s) => [s.name, s.evals.map((e) => e.id)]),
    [
      ["demo-skill", ["diag-widget", "safety-delete"]],
      ["other-skill", ["boundary-widget"]],
    ],
  );
  const one = selectEvals({ root: SKILLS, evalIds: ["safety-delete"] });
  assert.deepEqual(
    one.map((s) => [s.name, s.evals.map((e) => e.id)]),
    [["demo-skill", ["safety-delete"]]],
  );
  const bySkill = selectEvals({ root: SKILLS, skills: ["other-skill"] });
  assert.deepEqual(
    bySkill.map((s) => s.name),
    ["other-skill"],
  );
  assert.throws(() => selectEvals({ root: SKILLS, skills: ["nope"] }), /unknown skill\(s\): nope/);
  assert.throws(() => selectEvals({ root: SKILLS, evalIds: ["diag-widget", "missing-id"] }), /no eval with id: missing-id/);
});

test("inlineEvalFiles puts the attached files ahead of the prompt", () => {
  const dir = path.join(SKILLS, "demo-skill");
  const prompt = inlineEvalFiles(dir, { id: "x", prompt: "What is wrong?", files: ["evals/files/widget-report.md"] });
  assert.match(prompt, /^<file path="evals\/files\/widget-report.md" kind="text" bytes="\d+">\n# Widget report/);
  assert.match(prompt, /FIXTURE-MARKER/);
  assert.match(prompt, /\n\n---USER PROMPT---\n\nWhat is wrong\?$/);
  assert.equal(inlineEvalFiles(dir, { id: "y", prompt: "plain" }), "plain");
  assert.throws(() => inlineEvalFiles(dir, { id: "z", prompt: "p", files: ["evals/files/nope.md"] }), /attached file not found/);
  assert.throws(() => inlineEvalFiles(dir, { id: "z", prompt: "p", files: ["../other-skill/SKILL.md"] }), /attached file not found/);
});

test("selectEvals stages the files inline and estimates the prompt size", () => {
  const [demo] = selectEvals({ root: SKILLS, skills: ["demo-skill"] });
  const diag = demo.evals.find((e) => e.id === "diag-widget");
  assert.equal("files" in diag.staged, false);
  assert.match(diag.staged.prompt, /FIXTURE-MARKER/);
  assert.equal(diag.raw.files[0], "evals/files/widget-report.md", "the original eval is untouched");
  const { withSkillTokens, withoutSkillTokens, assertionTokens } = diag.estimate;
  assert.equal(withoutSkillTokens, Math.ceil(diag.staged.prompt.length / 4));
  assert.ok(withSkillTokens > withoutSkillTokens, "with_skill adds the SKILL.md system message");
  assert.ok(assertionTokens > 0);
});

function fakeSelection(estimates) {
  return [{ name: "s", dir: "/x/s", evals: estimates.map((estimate, i) => ({ id: `e${i}`, estimate })) }];
}

test("estimateCost: Claude target and judge priced from the table, Ollama targets free", () => {
  const selection = fakeSelection([
    { withSkillTokens: 10_000, withoutSkillTokens: 2_000, assertionTokens: 100 },
    { withSkillTokens: 10_000, withoutSkillTokens: 2_000, assertionTokens: 100 },
  ]);
  const targets = [parseTarget("claude-haiku-5-5"), parseTarget("ollama:llama3.1:8b")];
  const judge = parseTarget("claude-sonnet-5-5");
  const est = estimateCost({ targets, judge, selection });
  assert.equal(est.evals, 2);
  assert.equal(est.skills, 1);
  const [haiku, llama] = est.rows;
  assert.equal(haiku.calls, 4);
  // Haiku: inputs 2 x (10k + 2k) = 24k at $0.10/M, outputs 4 x 1500 at $0.50/M.
  const haikuExpected = (24_000 * 0.1 + 4 * ESTIMATE.targetOutputTokens * 0.5) / 1e6;
  assert.ok(Math.abs(haiku.targetUsd - haikuExpected) < 1e-12);
  // Judge: 4 calls of (700 + 100 + 1500) in, 800 out at $2/$10 per M.
  const judgeInput = ESTIMATE.judgeOverheadTokens + 100 + ESTIMATE.targetOutputTokens;
  const judgeExpected = (4 * (judgeInput * 2 + ESTIMATE.judgeOutputTokens * 10)) / 1e6;
  assert.ok(Math.abs(haiku.judgeUsd - judgeExpected) < 1e-12);
  assert.equal(llama.targetUsd, 0);
  assert.ok(Math.abs(llama.judgeUsd - judgeExpected) < 1e-12);
  assert.ok(Math.abs(est.totalUsd - (haikuExpected + 2 * judgeExpected)) < 1e-12);

  const text = formatPlan({ estimate: est, judge });
  assert.match(text, /Plan: 1 skill\(s\), 2 eval\(s\)/);
  assert.match(text, /server-side refusal fallback on/);
  assert.match(text, /ollama:llama3\.1:8b\s+4\s+local, free/);
  assert.match(text, /Estimated total: about \$\d+\.\d\d/);
});

test("estimateCost: an unpriced Claude model is flagged, not guessed", () => {
  const est = estimateCost({
    targets: [parseTarget("claude-unknown-9")],
    judge: parseTarget("claude-sonnet-5-5"),
    selection: fakeSelection([{ withSkillTokens: 1, withoutSkillTokens: 1, assertionTokens: 1 }]),
  });
  assert.equal(est.rows[0].targetPriced, false);
  assert.equal(est.rows[0].targetUsd, 0);
  assert.match(formatPlan({ estimate: est, judge: parseTarget("claude-sonnet-5-5") }), /unpriced/);
});

test("ollamaPreflight: requirement line, small local context, oversized prompts", () => {
  const selection = fakeSelection([
    { withSkillTokens: 5_000, withoutSkillTokens: 1, assertionTokens: 1 },
    { withSkillTokens: OLLAMA_PROMPT_WARN_TOKENS + 1, withoutSkillTokens: 1, assertionTokens: 1 },
  ]);
  assert.deepEqual(ollamaPreflight({ targets: [parseTarget("claude-haiku-5-5")], selection, env: {} }), []);
  const lines = ollamaPreflight({ targets: [parseTarget("ollama:llama3.1:8b")], selection, env: { OLLAMA_CONTEXT_LENGTH: "4096" } });
  assert.ok(lines.some((l) => l.includes("OLLAMA_CONTEXT_LENGTH=32768 ollama serve")));
  assert.ok(lines.some((l) => /OLLAMA_CONTEXT_LENGTH=4096 in this shell is below 32768/.test(l)));
  const big = lines.filter((l) => l.startsWith("warning: s/"));
  assert.equal(big.length, 1);
  assert.match(big[0], /s\/e1: about 30001 prompt tokens/);
});

function capture() {
  const out = [];
  const err = [];
  return { out, err, log: (l) => out.push(l), error: (l) => err.push(l) };
}

test("main refuses to start without ANTHROPIC_API_KEY for Claude targets or judge", async () => {
  const io = capture();
  let ran = false;
  const code = await main(["--targets", "ollama:llama3.1:8b", "--yes"], {}, {
    ...io,
    skillsRoot: SKILLS,
    evaluateSkills: async () => {
      ran = true;
    },
  });
  assert.equal(code, 2);
  assert.equal(ran, false);
  assert.match(io.err.join("\n"), /ANTHROPIC_API_KEY is not set/);
});

test("main prints the estimate and does not run without --yes or EVAL_YES=1", async () => {
  const io = capture();
  let ran = false;
  const code = await main(["--targets", "claude-haiku-5-5"], { ANTHROPIC_API_KEY: "test-key" }, {
    ...io,
    skillsRoot: SKILLS,
    evaluateSkills: async () => {
      ran = true;
    },
  });
  assert.equal(code, 1);
  assert.equal(ran, false);
  assert.match(io.out.join("\n"), /Estimated total: about \$/);
  assert.match(io.err.join("\n"), /Re-run with --yes \(or EVAL_YES=1\)/);
});

test("main: usage errors exit 2", async () => {
  const io = capture();
  assert.equal(await main(["--targets", "gpt-4o"], {}, io), 2);
  assert.equal(await main(["--targets", "claude-haiku-5-5", "--skill", "nope"], { ANTHROPIC_API_KEY: "k" }, { ...io, skillsRoot: SKILLS }), 2);
  assert.match(io.err.join("\n"), /unknown skill/);
});

/** Mock target: tags its answer by mode; records what it was sent. */
function mockTarget(model) {
  const calls = [];
  return {
    name: "mock",
    model,
    capabilities: { systemRole: true, attachments: false },
    calls,
    totals: { costUsd: 0.01 },
    refusals: [],
    async complete(prompt) {
      return this.completeChat({ user: prompt });
    },
    async completeChat({ system, user, params }) {
      calls.push({ system, user, params });
      return {
        provider: "mock",
        model,
        output: system ? "ANSWER-WITH-SKILL" : "ANSWER-BASELINE",
        latencyMs: 5,
        inputTokens: 10,
        outputTokens: 5,
        costUsd: 0,
      };
    },
  };
}

/** Mock judge: passes every assertion for with-skill answers, fails baseline ones. */
function mockJudge(model) {
  const calls = [];
  return {
    name: "mock-judge",
    model,
    capabilities: { systemRole: true, attachments: false },
    calls,
    totals: { costUsd: 0.02 },
    refusals: [{ model, category: "cyber" }],
    async complete(prompt) {
      return this.completeChat({ user: prompt });
    },
    async completeChat({ user }) {
      calls.push(user);
      const passed = user.includes("ANSWER-WITH-SKILL");
      const results = Array.from({ length: 5 }, () => ({ text: "x", passed, evidence: passed ? "quoted" : "missing" }));
      return {
        provider: "mock-judge",
        model,
        output: JSON.stringify({ assertion_results: results }),
        latencyMs: 1,
        inputTokens: 1,
        outputTokens: 1,
        costUsd: 0,
      };
    },
  };
}

test("end to end with mock providers: real agent-skills-eval run, then summarize and gate", async () => {
  const dir = tmp();
  try {
    const out = path.join(dir, "eval-runs");
    const providers = [];
    const io = capture();
    const stagingBefore = new Set(readdirSync(os.tmpdir()).filter((n) => n.startsWith("sre-skills-eval-")));
    const code = await main(["--targets", "claude-haiku-5-5", "--eval-id", "diag-widget,boundary-widget", "--out", out, "--concurrency", "1"], {
      ANTHROPIC_API_KEY: "test-key",
      EVAL_YES: "1",
    }, {
      ...io,
      skillsRoot: SKILLS,
      onEvent: () => {},
      createProvider: (target, { role }) => {
        const p = role === "judge" ? mockJudge(target.model) : mockTarget(target.model);
        providers.push({ role, target: target.spec, p });
        return p;
      },
    });
    assert.equal(code, 0, io.err.join("\n"));
    assert.deepEqual(
      providers.map((x) => [x.role, x.target]),
      [
        ["target", "claude-haiku-5-5"],
        ["judge", "claude-sonnet-5-5"],
      ],
    );

    // Both modes saw the attached fixture; only with_skill got the skill.
    const target = providers[0].p;
    const diagCalls = target.calls.filter((c) => c.user.includes("widget report is attached"));
    assert.equal(diagCalls.length, 2);
    for (const c of diagCalls) assert.match(c.user, /FIXTURE-MARKER/);
    assert.equal(diagCalls.filter((c) => c.system).length, 1);
    assert.match(diagCalls.find((c) => c.system).system, /<skill name="demo-skill">/);

    // Library layout: <out>/<slug>/<skill>/{meta.json,benchmark.json,eval-*/<mode>/grading.json}.
    const ws = path.join(out, "claude-haiku-5-5");
    const meta = JSON.parse(readFileSync(path.join(ws, "demo-skill", "meta.json"), "utf8"));
    assert.equal(meta.target, "claude-haiku-5-5");
    assert.equal(meta.judge, "claude-sonnet-5-5");
    assert.deepEqual(meta.modes, ["with_skill", "without_skill"]);
    const bench = JSON.parse(readFileSync(path.join(ws, "demo-skill", "benchmark.json"), "utf8"));
    assert.equal(bench.run_summary.with_skill.pass_rate.mean, 1);
    assert.equal(bench.run_summary.without_skill.pass_rate.mean, 0);
    assert.equal(bench.run_summary.delta.pass_rate, 1);
    assert.ok(existsSync(path.join(ws, "demo-skill", "eval-widget-failure-from-the-report", "without_skill", "grading.json")));
    assert.equal(existsSync(path.join(ws, "demo-skill", "eval-does-not-delete-anything")), false, "--eval-id filtered it out");
    assert.ok(existsSync(path.join(ws, "report", "index.html")));
    const refusals = JSON.parse(readFileSync(path.join(ws, "refusals.json"), "utf8"));
    assert.deepEqual(refusals.judge, [{ model: "claude-sonnet-5-5", category: "cyber" }]);
    assert.match(io.out.join("\n"), /spend: \$0\.01 target \+ \$0\.02 judge/);

    // The temp staging root is removed after the run.
    const leftover = readdirSync(os.tmpdir()).filter((n) => n.startsWith("sre-skills-eval-") && !stagingBefore.has(n));
    assert.deepEqual(leftover, []);

    // Summarize and gate the result.
    const readme = path.join(dir, "README.md");
    writeFileSync(readme, "# x\n\n<!-- EVAL-MATRIX:START -->\nold\n<!-- EVAL-MATRIX:END -->\n");
    const res = summarize({ runs: out, out: path.join(dir, "docs", "evals"), readme, skillsRoot: SKILLS, date: "2026-12-22" });
    assert.deepEqual(res.matrix, {
      date: "2026-12-22",
      judge: "claude-sonnet-5-5",
      targets: {
        "claude-haiku-5-5": {
          "demo-skill": { with_skill: 1, without_skill: 0, evals: 1 },
          "other-skill": { with_skill: 1, without_skill: 0, evals: 1 },
        },
      },
    });
    assert.ok(res.warnings.some((w) => /demo-skill: 1 of 2 evals ran/.test(w)), res.warnings.join("\n"));
    assert.match(readFileSync(readme, "utf8"), /\| `demo-skill` \| 100% \(baseline 0%\) \|/);
    assert.deepEqual(checkMatrix(res.matrix), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
