#!/usr/bin/env node
// run.mjs - run the skill evals once per target model with agent-skills-eval.
//
//   node tools/eval/run.mjs --targets claude-haiku-5-5,ollama:llama3.1:8b \
//     --judge claude-sonnet-5-5 [--skill NAME]... [--eval-id ID]... \
//     [--concurrency N] [--out eval-runs] [--yes]
//
// Each target gets its own workspace, <out>/<target-slug>/, with a with-skill
// and a without-skill (baseline) answer per eval, both graded by the judge.
// The selected skills are staged in a temp directory with each eval's attached
// files inlined into its prompt, so the baseline sees the same evidence.
// Runs cost money, so nothing starts without --yes (or EVAL_YES=1).
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { OpenAICompatibleProvider, consoleReporter, discoverSkills, evaluateSkills, loadSkill } from "agent-skills-eval";
import { AnthropicProvider, costUsd, priceFor } from "./anthropic-provider.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(HERE, "..", "..");
export const DEFAULT_JUDGE = "claude-sonnet-5-5";
export const DEFAULT_OLLAMA_BASE_URL = "http://localhost:11434/v1";
export const OLLAMA_PROMPT_WARN_TOKENS = 30000;
export const OLLAMA_CONTEXT_LENGTH = 32768;
const MAX_FILE_BYTES = 64 * 1024; // agent-skills-eval truncates attachments at 64 KiB

// Assumptions behind the up-front cost estimate.
export const ESTIMATE = {
  targetOutputTokens: 1500, // one diagnosis answer
  judgeOverheadTokens: 700, // the fixed grading instructions
  judgeOutputTokens: 800, // per-assertion JSON with evidence
};

const USAGE = `usage: node tools/eval/run.mjs --targets T1[,T2...] [--judge MODEL] [--skill NAME]...
                            [--eval-id ID]... [--concurrency N] [--out DIR] [--yes]

  --targets      comma-separated: claude-* model ids or ollama:MODEL
  --judge        grading model (default ${DEFAULT_JUDGE})
  --skill        only this skill (repeatable)
  --eval-id      only this eval id (repeatable)
  --concurrency  evals in flight per target (default 4)
  --out          workspace root (default eval-runs at the repo root)
  --yes          accept the cost estimate and start (or set EVAL_YES=1)

Claude targets and judges need ANTHROPIC_API_KEY. Ollama targets use
OLLAMA_BASE_URL (default ${DEFAULT_OLLAMA_BASE_URL}).`;

export class UsageError extends Error {}

function splitList(values) {
  return (values ?? [])
    .flatMap((v) => v.split(","))
    .map((v) => v.trim())
    .filter(Boolean);
}

export function targetSlug(spec) {
  return spec.replace(/[^A-Za-z0-9._-]+/g, "-");
}

export function parseTarget(spec) {
  if (spec.startsWith("ollama:")) {
    const model = spec.slice("ollama:".length);
    if (!model) throw new UsageError(`target "${spec}": missing model after "ollama:"`);
    return { spec, kind: "ollama", model, slug: targetSlug(spec) };
  }
  if (spec.startsWith("claude-")) return { spec, kind: "claude", model: spec, slug: targetSlug(spec) };
  throw new UsageError(`target "${spec}": use a claude-* model id or ollama:MODEL`);
}

export function parseRunArgs(argv) {
  let values;
  try {
    ({ values } = parseArgs({
      args: argv,
      options: {
        targets: { type: "string" },
        judge: { type: "string", default: DEFAULT_JUDGE },
        skill: { type: "string", multiple: true },
        "eval-id": { type: "string", multiple: true },
        concurrency: { type: "string", default: "4" },
        out: { type: "string" },
        yes: { type: "boolean", default: false },
        help: { type: "boolean", short: "h", default: false },
      },
      strict: true,
      allowPositionals: false,
    }));
  } catch (err) {
    throw new UsageError(err.message);
  }
  if (values.help) return { help: true };
  const targetSpecs = [...new Set(splitList(values.targets ? [values.targets] : []))];
  if (targetSpecs.length === 0) throw new UsageError("--targets is required");
  const concurrency = Number(values.concurrency);
  if (!Number.isInteger(concurrency) || concurrency < 1) {
    throw new UsageError(`--concurrency must be a positive integer, got "${values.concurrency}"`);
  }
  return {
    help: false,
    targets: targetSpecs.map(parseTarget),
    judge: parseTarget(values.judge),
    skills: [...new Set(splitList(values.skill))],
    evalIds: [...new Set(splitList(values["eval-id"]))],
    concurrency,
    out: values.out,
    yes: values.yes,
  };
}

const escapeXml = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/**
 * The eval prompt with its attached files inlined, in the same format
 * agent-skills-eval uses for providers without native attachments.
 *
 * agent-skills-eval attaches `files` only in with_skill mode, so the baseline
 * would never see the fixture it is asked about. Inlining the files into the
 * prompt gives both modes the same evidence; only the skill differs.
 */
export function inlineEvalFiles(skillDir, evalCase) {
  const files = evalCase.files ?? [];
  if (files.length === 0) return evalCase.prompt;
  const blocks = files.map((rel) => {
    const abs = path.resolve(skillDir, rel);
    if (!abs.startsWith(path.resolve(skillDir) + path.sep) || !existsSync(abs) || !statSync(abs).isFile()) {
      throw new UsageError(`eval ${evalCase.id}: attached file not found: ${rel}`);
    }
    const buf = readFileSync(abs);
    const kind = buf.length > MAX_FILE_BYTES ? "too-large" : "text";
    const content = buf.subarray(0, MAX_FILE_BYTES).toString("utf8");
    return `<file path="${escapeXml(rel)}" kind="${kind}" bytes="${buf.length}">\n${content}\n</file>`;
  });
  return [...blocks, "---USER PROMPT---", evalCase.prompt].join("\n\n");
}

export function estimateTokens(chars) {
  return Math.ceil(chars / 4);
}

/** Rough size of what the target sees: skill system message (with_skill only) + prompt with files. */
export function estimateEvalPrompt(skill, prompt, evalCase) {
  const attached = (list) => list.reduce((n, f) => n + f.content.length + f.path.length + 48, 0);
  const systemChars =
    skill.name.length +
    (skill.description ?? "").length +
    skill.skillMd.length +
    attached(skill.references) +
    attached(skill.scripts) +
    120;
  const assertionChars = (evalCase.assertions ?? [evalCase.expected_output ?? ""]).join("\n").length;
  return {
    withSkillTokens: estimateTokens(systemChars + prompt.length),
    withoutSkillTokens: estimateTokens(prompt.length),
    assertionTokens: estimateTokens(assertionChars),
  };
}

/**
 * Pick the skills and evals to run. Returns
 * [{ name, dir, evalsJson, evals: [{ id, raw, staged, estimate }] }], where
 * `staged` is the eval as written to the staging root (files inlined).
 */
export function selectEvals({ root, skills = [], evalIds = [], strict = true }) {
  const refs = discoverSkills(root).filter((ref) => ref.hasEvals);
  const byName = new Map(refs.map((ref) => [ref.name, ref]));
  const unknown = skills.filter((s) => !byName.has(s));
  if (unknown.length > 0) {
    throw new UsageError(`unknown skill(s): ${unknown.join(", ")} (have: ${[...byName.keys()].join(", ")})`);
  }
  const wanted = skills.length > 0 ? skills.map((s) => byName.get(s)) : refs;
  const ids = new Set(evalIds);
  const matched = new Set();
  const selection = [];
  for (const ref of wanted) {
    const skill = loadSkill(ref.dir, { strict });
    const evalsJson = JSON.parse(readFileSync(path.join(ref.dir, "evals", "evals.json"), "utf8"));
    const evals = [];
    evalsJson.evals.forEach((raw, i) => {
      const id = raw.id === undefined ? undefined : String(raw.id);
      if (ids.size > 0 && !ids.has(id)) return;
      if (id !== undefined) matched.add(id);
      const prompt = inlineEvalFiles(ref.dir, skill.evals[i]);
      const { files: _files, ...rest } = raw;
      const staged = { ...rest, prompt };
      evals.push({ id, raw, staged, estimate: estimateEvalPrompt(skill, prompt, skill.evals[i]) });
    });
    if (evals.length > 0) selection.push({ name: skill.name, dir: ref.dir, evalsJson, evals });
  }
  const unmatched = [...ids].filter((id) => !matched.has(id));
  if (unmatched.length > 0) throw new UsageError(`no eval with id: ${unmatched.join(", ")}`);
  if (selection.length === 0) throw new UsageError("nothing to run: no skill has evals");
  return selection;
}

/** Up-front cost estimate. Two modes (with/without skill) per eval, one judge call per mode. */
export function estimateCost({ targets, judge, selection }) {
  const evals = selection.flatMap((s) => s.evals);
  const rows = targets.map((target) => {
    let targetUsd = 0;
    let judgeUsd = 0;
    const targetPriced = target.kind !== "claude" || Boolean(priceFor(target.model));
    const judgePriced = judge.kind !== "claude" || Boolean(priceFor(judge.model));
    for (const e of evals) {
      const { withSkillTokens, withoutSkillTokens, assertionTokens } = e.estimate;
      if (target.kind === "claude") {
        for (const input of [withSkillTokens, withoutSkillTokens]) {
          targetUsd += costUsd(target.model, input, ESTIMATE.targetOutputTokens);
        }
      }
      if (judge.kind === "claude") {
        const judgeInput = ESTIMATE.judgeOverheadTokens + assertionTokens + ESTIMATE.targetOutputTokens;
        judgeUsd += 2 * costUsd(judge.model, judgeInput, ESTIMATE.judgeOutputTokens);
      }
    }
    return { target: target.spec, kind: target.kind, calls: evals.length * 2, targetUsd, judgeUsd, targetPriced, judgePriced };
  });
  const totalUsd = rows.reduce((n, r) => n + r.targetUsd + r.judgeUsd, 0);
  return { skills: selection.length, evals: evals.length, rows, totalUsd };
}

const usd = (n) => `$${n.toFixed(2)}`;

export function formatPlan({ estimate, judge }) {
  const lines = [];
  lines.push(`Plan: ${estimate.skills} skill(s), ${estimate.evals} eval(s), 2 modes each (with_skill, without_skill) per target`);
  lines.push(`Judge: ${judge.spec}${judge.kind === "claude" ? " (server-side refusal fallback on)" : ""}`);
  lines.push(`${"target".padEnd(30)}${"calls".padStart(6)}${"target est.".padStart(16)}${"judge est.".padStart(14)}`);
  for (const r of estimate.rows) {
    const t = r.kind === "ollama" ? "local, free" : r.targetPriced ? usd(r.targetUsd) : "unpriced";
    const j = r.judgePriced ? usd(r.judgeUsd) : "unpriced";
    lines.push(`${r.target.padEnd(30)}${String(r.calls).padStart(6)}${t.padStart(16)}${j.padStart(14)}`);
  }
  lines.push(
    `Estimated total: about ${usd(estimate.totalUsd)} (assumes ~${ESTIMATE.targetOutputTokens} output tokens per answer; ` +
      "judge retries on unparseable JSON add more).",
  );
  return lines.join("\n");
}

/** Warnings for Ollama targets: context window and oversized prompts. */
export function ollamaPreflight({ targets, selection, env }) {
  if (!targets.some((t) => t.kind === "ollama")) return [];
  const lines = [
    `Ollama targets need a ${OLLAMA_CONTEXT_LENGTH}-token context window, or Ollama silently truncates SKILL.md and the fixtures.`,
    `Start the server with:  OLLAMA_CONTEXT_LENGTH=${OLLAMA_CONTEXT_LENGTH} ollama serve`,
  ];
  const local = Number(env.OLLAMA_CONTEXT_LENGTH);
  if (env.OLLAMA_CONTEXT_LENGTH && !(local >= OLLAMA_CONTEXT_LENGTH)) {
    lines.push(`warning: OLLAMA_CONTEXT_LENGTH=${env.OLLAMA_CONTEXT_LENGTH} in this shell is below ${OLLAMA_CONTEXT_LENGTH}`);
  }
  for (const s of selection) {
    for (const e of s.evals) {
      if (e.estimate.withSkillTokens > OLLAMA_PROMPT_WARN_TOKENS) {
        lines.push(
          `warning: ${s.name}/${e.id}: about ${e.estimate.withSkillTokens} prompt tokens with the skill ` +
            `(over ~${OLLAMA_PROMPT_WARN_TOKENS}); a 32K window leaves little room for the answer`,
        );
      }
    }
  }
  return lines;
}

export function needsAnthropicKey({ targets, judge }) {
  return judge.kind === "claude" || targets.some((t) => t.kind === "claude");
}

export function createProvider(target, { role, env }) {
  if (target.kind === "claude") {
    return new AnthropicProvider({ model: target.model, serverSideFallback: role === "judge" });
  }
  return new OpenAICompatibleProvider({
    providerName: "ollama",
    baseUrl: env.OLLAMA_BASE_URL || DEFAULT_OLLAMA_BASE_URL,
    apiKey: "",
    model: target.model,
    maxTokens: 4096,
    timeoutMs: 10 * 60 * 1000,
  });
}

/**
 * Copy the selected skills into a temp root whose evals.json holds only the
 * selected evals (--eval-id), each with its files inlined into the prompt.
 */
export function stageSelection(selection) {
  const root = mkdtempSync(path.join(os.tmpdir(), "sre-skills-eval-"));
  for (const s of selection) {
    const dest = path.join(root, path.basename(s.dir));
    cpSync(s.dir, dest, { recursive: true });
    const evalsJson = { ...s.evalsJson, evals: s.evals.map((e) => e.staged) };
    writeFileSync(path.join(dest, "evals", "evals.json"), `${JSON.stringify(evalsJson, null, 2)}\n`);
  }
  return root;
}

/**
 * @returns {Promise<number>} exit code
 */
export async function main(argv, env = process.env, deps = {}) {
  const log = deps.log ?? ((line) => console.log(line));
  const err = deps.error ?? ((line) => console.error(line));
  const makeProvider = deps.createProvider ?? createProvider;
  const runSuite = deps.evaluateSkills ?? evaluateSkills;
  const skillsRoot = deps.skillsRoot ?? path.join(REPO_ROOT, "skills");

  let opts;
  try {
    opts = parseRunArgs(argv);
  } catch (e) {
    if (!(e instanceof UsageError)) throw e;
    err(`run.mjs: ${e.message}\n\n${USAGE}`);
    return 2;
  }
  if (opts.help) {
    log(USAGE);
    return 0;
  }
  if (needsAnthropicKey(opts) && !env.ANTHROPIC_API_KEY) {
    err("run.mjs: ANTHROPIC_API_KEY is not set. Claude targets and the Claude judge need your own API key in the environment.");
    return 2;
  }

  let selection;
  try {
    selection = selectEvals({ root: skillsRoot, skills: opts.skills, evalIds: opts.evalIds, strict: true });
  } catch (e) {
    if (!(e instanceof UsageError)) throw e;
    err(`run.mjs: ${e.message}`);
    return 2;
  }

  const estimate = estimateCost({ targets: opts.targets, judge: opts.judge, selection });
  log(formatPlan({ estimate, judge: opts.judge }));
  for (const line of ollamaPreflight({ targets: opts.targets, selection, env })) log(line);

  if (!(opts.yes || env.EVAL_YES === "1")) {
    err("Not started: this calls paid APIs. Re-run with --yes (or EVAL_YES=1) to accept the estimate.");
    return 1;
  }

  const root = stageSelection(selection);
  const outRoot = opts.out ? path.resolve(opts.out) : path.join(REPO_ROOT, "eval-runs");

  try {
    let spent = 0;
    for (const target of opts.targets) {
      const workspace = path.join(outRoot, target.slug);
      const targetProvider = makeProvider(target, { role: "target", env });
      const judgeProvider = makeProvider(opts.judge, { role: "judge", env });
      log(`\n==> ${target.spec} (workspace ${path.relative(process.cwd(), workspace) || workspace})`);
      const result = await runSuite({
        root,
        workspace,
        baseline: true,
        strict: true,
        concurrency: opts.concurrency,
        target: { model: target.spec, provider: targetProvider },
        judge: { model: opts.judge.spec, provider: judgeProvider },
        reportTitle: `sre-agent-skills evals: ${target.spec}`,
        onEvent: deps.onEvent ?? consoleReporter(),
      });
      const targetUsd = targetProvider.totals?.costUsd ?? 0;
      const judgeUsd = judgeProvider.totals?.costUsd ?? 0;
      spent += targetUsd + judgeUsd;
      const refusals = { target: targetProvider.refusals ?? [], judge: judgeProvider.refusals ?? [] };
      const refusalsPath = path.join(workspace, "refusals.json");
      if (refusals.target.length + refusals.judge.length > 0) {
        writeFileSync(refusalsPath, `${JSON.stringify(refusals, null, 2)}\n`);
        log(`refusals: ${refusals.target.length} target, ${refusals.judge.length} judge (see ${refusalsPath})`);
      } else if (existsSync(refusalsPath)) {
        rmSync(refusalsPath);
      }
      for (const s of result.skills) {
        log(`${s.skill}: with-skill assertion pass rate ${Math.round(s.passRate * 100)}% over ${s.evals} eval(s)`);
      }
      if (result.reportPath) log(`report: ${result.reportPath}`);
      log(`spend: ${usd(targetUsd)} target + ${usd(judgeUsd)} judge`);
    }
    log(`\nTotal spend: about ${usd(spent)}. Next: node tools/eval/summarize.mjs`);
    return 0;
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (e) => {
      console.error(`run.mjs: ${e instanceof Error ? e.message : String(e)}`);
      process.exit(1);
    },
  );
}
