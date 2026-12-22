#!/usr/bin/env node
// gate.mjs - the release gate over a published eval matrix.
//
//   node tools/eval/gate.mjs docs/evals/<date>/matrix.json [--skills skills]
//
// Passes only if:
//   - on claude-haiku-5-5, every skill has a with-skill pass rate of at least
//     80% and above its no-skill baseline
//   - on every local (ollama:) target, every skill's with-skill pass rate is
//     at or above its baseline
// With --skills, every skill in that directory must have results too.
// Exit 0 = pass, 1 = gate failed, 2 = usage or unreadable matrix.
import { existsSync, readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

export const GATED_TARGET = "claude-haiku-5-5";
export const MIN_WITH_SKILL = 0.8;
const EPS = 1e-9;

const USAGE = "usage: node tools/eval/gate.mjs MATRIX.json [--skills DIR]";

const pct = (v) => `${(v * 100).toFixed(1)}%`;
const isNum = (v) => typeof v === "number" && Number.isFinite(v);

/** Skill names that have an evals/evals.json under `root`. */
export function skillsWithEvals(root) {
  return readdirSync(root, { withFileTypes: true })
    .filter((e) => e.isDirectory() && existsSync(path.join(root, e.name, "evals", "evals.json")))
    .map((e) => e.name)
    .sort();
}

/** @returns {string[]} one line per failure; empty means the gate passes */
export function checkMatrix(matrix, { requiredSkills = [] } = {}) {
  const failures = [];
  const targets = matrix?.targets;
  if (!targets || typeof targets !== "object") return ["matrix has no targets"];
  const skills = [...new Set([...requiredSkills, ...Object.values(targets).flatMap((t) => Object.keys(t))])].sort();

  const check = (target, rule) => {
    for (const skill of skills) {
      const entry = targets[target][skill];
      const where = `${target} / ${skill}`;
      if (!entry) {
        failures.push(`${where}: no results`);
        continue;
      }
      if (!isNum(entry.with_skill)) {
        failures.push(`${where}: with_skill pass rate missing`);
        continue;
      }
      if (!isNum(entry.without_skill)) {
        failures.push(`${where}: baseline (without_skill) missing; run with the baseline on`);
        continue;
      }
      rule(where, entry.with_skill, entry.without_skill);
    }
  };

  if (!targets[GATED_TARGET]) {
    failures.push(`${GATED_TARGET}: no results (required for a release)`);
  } else {
    check(GATED_TARGET, (where, withSkill, baseline) => {
      if (withSkill + EPS < MIN_WITH_SKILL) {
        failures.push(`${where}: with_skill ${pct(withSkill)} is below the ${pct(MIN_WITH_SKILL)} minimum`);
      }
      if (!(withSkill > baseline + EPS)) {
        failures.push(`${where}: with_skill ${pct(withSkill)} is not above the baseline ${pct(baseline)}`);
      }
    });
  }

  for (const target of Object.keys(targets).sort()) {
    if (!target.startsWith("ollama:")) continue;
    check(target, (where, withSkill, baseline) => {
      if (withSkill + EPS < baseline) {
        failures.push(`${where}: with_skill ${pct(withSkill)} is below the baseline ${pct(baseline)}`);
      }
    });
  }
  return failures;
}

export function main(argv, { log = console.log, error = console.error } = {}) {
  let parsed;
  try {
    parsed = parseArgs({
      args: argv,
      options: { skills: { type: "string" }, help: { type: "boolean", short: "h", default: false } },
      strict: true,
      allowPositionals: true,
    });
  } catch (e) {
    error(`gate.mjs: ${e.message}\n${USAGE}`);
    return 2;
  }
  if (parsed.values.help) {
    log(USAGE);
    return 0;
  }
  if (parsed.positionals.length !== 1) {
    error(USAGE);
    return 2;
  }
  const file = parsed.positionals[0];
  let matrix;
  try {
    matrix = JSON.parse(readFileSync(file, "utf8"));
  } catch (e) {
    error(`gate.mjs: cannot read ${file}: ${e.message}`);
    return 2;
  }
  let requiredSkills = [];
  if (parsed.values.skills) {
    try {
      requiredSkills = skillsWithEvals(parsed.values.skills);
    } catch (e) {
      error(`gate.mjs: cannot list skills in ${parsed.values.skills}: ${e.message}`);
      return 2;
    }
  }
  const failures = checkMatrix(matrix, { requiredSkills });
  if (failures.length > 0) {
    error(`gate: FAILED for ${file} (${failures.length} problem${failures.length === 1 ? "" : "s"})`);
    for (const f of failures) error(`  - ${f}`);
    return 1;
  }
  const nTargets = Object.keys(matrix.targets).length;
  log(`gate: OK (${file}, judge ${matrix.judge ?? "unknown"}, ${nTargets} target${nTargets === 1 ? "" : "s"})`);
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main(process.argv.slice(2)));
}
