#!/usr/bin/env node
// summarize.mjs - publish the eval results.
//
//   node tools/eval/summarize.mjs [--runs eval-runs] [--out docs/evals]
//     [--readme README.md] [--skills skills] [--date YYYY-MM-DD]
//
// Reads every <runs>/<target-slug>/<skill>/{meta.json,benchmark.json}, writes
// <out>/<date>/matrix.json, copies each target's HTML report next to it as
// <target-slug>.html, and rewrites the README table between the EVAL-MATRIX
// markers.
import { existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { REPO_ROOT, targetSlug } from "./run.mjs";

export const START = "<!-- EVAL-MATRIX:START -->";
export const END = "<!-- EVAL-MATRIX:END -->";

const USAGE = `usage: node tools/eval/summarize.mjs [--runs DIR] [--out DIR] [--readme FILE] [--skills DIR] [--date YYYY-MM-DD]

  --runs    eval workspaces written by run.mjs (default eval-runs)
  --out     where dated result folders go (default docs/evals)
  --readme  README to rewrite between the EVAL-MATRIX markers (default README.md)
  --skills  skills root, used to flag partial runs (default skills)
  --date    folder name (default: today, local time)`;

const readJson = (file) => JSON.parse(readFileSync(file, "utf8"));
const isDir = (p) => existsSync(p) && statSync(p).isDirectory();

export function localDate(d = new Date()) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Number of evals with a graded with_skill run in a skill workspace. */
export function countEvals(skillDir) {
  return readdirSync(skillDir, { withFileTypes: true }).filter(
    (e) => e.isDirectory() && e.name.startsWith("eval-") && existsSync(path.join(skillDir, e.name, "with_skill", "grading.json")),
  ).length;
}

/**
 * One entry per target workspace:
 * { slug, target, judges: Set, skills: { name: { with_skill, without_skill, evals } }, report }
 */
export function collectRuns(runsDir) {
  if (!isDir(runsDir)) throw new Error(`no eval runs at ${runsDir} (run run.mjs first)`);
  const runs = [];
  for (const entry of readdirSync(runsDir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    if (!entry.isDirectory() || entry.name.startsWith(".")) continue;
    const workspace = path.join(runsDir, entry.name);
    const run = { slug: entry.name, target: undefined, judges: new Set(), skills: {}, report: undefined };
    for (const sub of readdirSync(workspace, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
      if (!sub.isDirectory()) continue;
      const skillDir = path.join(workspace, sub.name);
      const metaPath = path.join(skillDir, "meta.json");
      const benchPath = path.join(skillDir, "benchmark.json");
      if (!existsSync(metaPath) || !existsSync(benchPath)) continue;
      const meta = readJson(metaPath);
      const summary = readJson(benchPath).run_summary ?? {};
      if (run.target !== undefined && meta.target !== run.target) {
        throw new Error(`${workspace} mixes targets ${run.target} and ${meta.target}`);
      }
      run.target = meta.target;
      run.judges.add(meta.judge);
      run.skills[meta.name] = {
        with_skill: summary.with_skill?.pass_rate?.mean ?? null,
        without_skill: summary.without_skill?.pass_rate?.mean ?? null,
        evals: countEvals(skillDir),
      };
    }
    if (run.target === undefined) continue;
    const report = path.join(workspace, "report", "index.html");
    if (existsSync(report)) run.report = report;
    runs.push(run);
  }
  if (runs.length === 0) throw new Error(`no benchmark results under ${runsDir}`);
  return runs;
}

export function buildMatrix(runs, date) {
  const judges = new Set(runs.flatMap((r) => [...r.judges]));
  if (judges.size !== 1) {
    throw new Error(`results come from more than one judge (${[...judges].join(", ")}); re-run so every target uses the same judge`);
  }
  const targets = {};
  for (const run of [...runs].sort((a, b) => a.target.localeCompare(b.target))) {
    if (targets[run.target]) throw new Error(`two workspaces hold results for ${run.target}`);
    targets[run.target] = Object.fromEntries(Object.entries(run.skills).sort(([a], [b]) => a.localeCompare(b)));
  }
  return { date, judge: [...judges][0], targets };
}

const pct = (v) => `${Math.round(v * 100)}%`;

export function formatCell(entry) {
  if (!entry || typeof entry.with_skill !== "number") return "n/a";
  if (typeof entry.without_skill !== "number") return pct(entry.with_skill);
  return `${pct(entry.with_skill)} (baseline ${pct(entry.without_skill)})`;
}

/**
 * The README block. `links.reports` maps target -> relative href;
 * `links.matrix` and `links.docs` are the matrix.json and docs/evals.md hrefs.
 */
export function renderMatrixMarkdown(matrix, links = {}) {
  const targets = Object.keys(matrix.targets).sort();
  const skills = [...new Set(targets.flatMap((t) => Object.keys(matrix.targets[t])))].sort();
  const reports = targets
    .filter((t) => links.reports?.[t])
    .map((t) => `[${t}](${links.reports[t]})`)
    .join(", ");
  const lines = [
    `Latest eval run: **${matrix.date}**, graded by \`${matrix.judge}\`. Each cell is the with-skill pass rate ` +
      "(the mean share of assertions passed per eval), with the no-skill baseline in parentheses.",
    "",
    `| Skill | ${targets.map((t) => `\`${t}\``).join(" | ")} |`,
    `| --- | ${targets.map(() => "---").join(" | ")} |`,
    ...skills.map((s) => `| \`${s}\` | ${targets.map((t) => formatCell(matrix.targets[t][s])).join(" | ")} |`),
    "",
  ];
  const refs = [];
  if (reports) refs.push(`Reports: ${reports}.`);
  if (links.matrix) refs.push(`Raw numbers: [matrix.json](${links.matrix}).`);
  if (links.docs) refs.push(`How to run and read them: [docs/evals.md](${links.docs}).`);
  lines.push(refs.join(" "));
  return lines.join("\n");
}

export function rewriteReadme(text, block) {
  const start = text.indexOf(START);
  const end = text.indexOf(END);
  if (start < 0 || end < 0 || end < start) {
    throw new Error(`README must contain ${START} followed by ${END}`);
  }
  return `${text.slice(0, start + START.length)}\n${block}\n${text.slice(end)}`;
}

function relHref(fromFile, toFile) {
  return path.relative(path.dirname(fromFile), toFile).split(path.sep).join("/");
}

export function summarize({ runs, out, readme, skillsRoot, date = localDate() }) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) throw new Error(`--date must be YYYY-MM-DD, got "${date}"`);
  const collected = collectRuns(runs);
  const matrix = buildMatrix(collected, date);
  const warnings = [];
  // Check the README markers before writing anything.
  const before = readme ? readFileSync(readme, "utf8") : undefined;
  if (readme) rewriteReadme(before, "");

  if (skillsRoot && isDir(skillsRoot)) {
    for (const [target, skills] of Object.entries(matrix.targets)) {
      for (const [skill, entry] of Object.entries(skills)) {
        const evalsFile = path.join(skillsRoot, skill, "evals", "evals.json");
        if (!existsSync(evalsFile)) {
          warnings.push(`${target} / ${skill}: no such skill in ${skillsRoot}; stale workspace?`);
          continue;
        }
        const expected = readJson(evalsFile).evals?.length ?? 0;
        if (entry.evals !== expected) {
          warnings.push(`${target} / ${skill}: ${entry.evals} of ${expected} evals ran (partial run with --eval-id?)`);
        }
      }
    }
  }

  const dir = path.join(out, date);
  mkdirSync(dir, { recursive: true });
  const matrixPath = path.join(dir, "matrix.json");
  writeFileSync(matrixPath, `${JSON.stringify(matrix, null, 2)}\n`);

  const reportPaths = {};
  const home = os.homedir();
  for (const run of collected) {
    if (!run.report) {
      warnings.push(`${run.target}: no HTML report in ${path.join(runs, run.slug, "report")}`);
      continue;
    }
    const dest = path.join(dir, `${targetSlug(run.target)}.html`);
    let html = readFileSync(run.report, "utf8");
    if (home && home !== "/" && html.includes(home)) {
      html = html.split(home).join("~");
      warnings.push(`${run.target}: replaced your home directory path with ~ in the published report`);
    }
    writeFileSync(dest, html);
    reportPaths[run.target] = dest;
  }

  let readmeChanged = false;
  if (readme) {
    const block = renderMatrixMarkdown(matrix, {
      reports: Object.fromEntries(Object.entries(reportPaths).map(([t, p]) => [t, relHref(readme, p)])),
      matrix: relHref(readme, matrixPath),
      docs: relHref(readme, path.join(REPO_ROOT, "docs", "evals.md")),
    });
    const after = rewriteReadme(before, block);
    if (after !== before) {
      writeFileSync(readme, after);
      readmeChanged = true;
    }
  }
  return { matrix, matrixPath, reportPaths, readmeChanged, warnings };
}

export function main(argv, { log = console.log, error = console.error } = {}) {
  let values;
  try {
    ({ values } = parseArgs({
      args: argv,
      options: {
        runs: { type: "string" },
        out: { type: "string" },
        readme: { type: "string" },
        skills: { type: "string" },
        date: { type: "string" },
        help: { type: "boolean", short: "h", default: false },
      },
      strict: true,
      allowPositionals: false,
    }));
  } catch (e) {
    error(`summarize.mjs: ${e.message}\n\n${USAGE}`);
    return 2;
  }
  if (values.help) {
    log(USAGE);
    return 0;
  }
  const at = (value, fallback) => (value ? path.resolve(value) : path.join(REPO_ROOT, fallback));
  let result;
  try {
    result = summarize({
      runs: at(values.runs, "eval-runs"),
      out: at(values.out, path.join("docs", "evals")),
      readme: at(values.readme, "README.md"),
      skillsRoot: at(values.skills, "skills"),
      date: values.date ?? localDate(),
    });
  } catch (e) {
    error(`summarize.mjs: ${e.message}`);
    return 1;
  }
  for (const w of result.warnings) error(`warning: ${w}`);
  log(`wrote ${path.relative(process.cwd(), result.matrixPath)}`);
  for (const p of Object.values(result.reportPaths)) log(`wrote ${path.relative(process.cwd(), p)}`);
  log(result.readmeChanged ? "rewrote the README eval matrix" : "README eval matrix unchanged");
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main(process.argv.slice(2)));
}
