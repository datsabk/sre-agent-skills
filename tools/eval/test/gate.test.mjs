// Unit tests for the release gate.
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { MIN_WITH_SKILL, checkMatrix, main, skillsWithEvals } from "../gate.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SKILLS = path.join(HERE, "fixtures", "skills");

const cell = (withSkill, withoutSkill, evals = 5) => ({ with_skill: withSkill, without_skill: withoutSkill, evals });

function passing() {
  return {
    date: "2026-12-22",
    judge: "claude-sonnet-5-5",
    targets: {
      "claude-haiku-5-5": { "demo-skill": cell(0.9, 0.4), "other-skill": cell(0.8, 0.79) },
      "ollama:llama3.1:8b": { "demo-skill": cell(0.5, 0.5), "other-skill": cell(0.3, 0.1) },
      "ollama:qwen2.5-coder:7b": { "demo-skill": cell(0.6, 0.2), "other-skill": cell(0.4, 0.4) },
    },
  };
}

test("a matrix that meets every rule passes", () => {
  assert.equal(MIN_WITH_SKILL, 0.8);
  assert.deepEqual(checkMatrix(passing()), []);
});

test("haiku below 80% fails", () => {
  const m = passing();
  m.targets["claude-haiku-5-5"]["demo-skill"] = cell(0.79, 0.4);
  assert.deepEqual(checkMatrix(m), ["claude-haiku-5-5 / demo-skill: with_skill 79.0% is below the 80.0% minimum"]);
});

test("haiku must beat the baseline, not just tie it", () => {
  const m = passing();
  m.targets["claude-haiku-5-5"]["other-skill"] = cell(0.85, 0.85);
  assert.deepEqual(checkMatrix(m), ["claude-haiku-5-5 / other-skill: with_skill 85.0% is not above the baseline 85.0%"]);
});

test("haiku can fail both rules at once", () => {
  const m = passing();
  m.targets["claude-haiku-5-5"]["demo-skill"] = cell(0.5, 0.6);
  assert.equal(checkMatrix(m).length, 2);
});

test("a local target below its baseline fails; equal is fine", () => {
  const m = passing();
  m.targets["ollama:llama3.1:8b"]["demo-skill"] = cell(0.4, 0.45);
  assert.deepEqual(checkMatrix(m), ["ollama:llama3.1:8b / demo-skill: with_skill 40.0% is below the baseline 45.0%"]);
});

test("non-gated Claude targets are published but not gated", () => {
  const m = passing();
  m.targets["claude-opus-5-5"] = { "demo-skill": cell(0.1, 0.9), "other-skill": cell(0.1, 0.9) };
  assert.deepEqual(checkMatrix(m), []);
});

test("missing haiku results, skills or baselines fail", () => {
  const noHaiku = passing();
  delete noHaiku.targets["claude-haiku-5-5"];
  assert.deepEqual(checkMatrix(noHaiku), ["claude-haiku-5-5: no results (required for a release)"]);

  const missingSkill = passing();
  delete missingSkill.targets["ollama:qwen2.5-coder:7b"]["other-skill"];
  assert.deepEqual(checkMatrix(missingSkill), ["ollama:qwen2.5-coder:7b / other-skill: no results"]);

  const noBaseline = passing();
  noBaseline.targets["claude-haiku-5-5"]["demo-skill"] = cell(0.9, null);
  assert.deepEqual(checkMatrix(noBaseline), ["claude-haiku-5-5 / demo-skill: baseline (without_skill) missing; run with the baseline on"]);

  assert.deepEqual(checkMatrix({}), ["matrix has no targets"]);
});

test("required skills must appear in the matrix", () => {
  const failures = checkMatrix(passing(), { requiredSkills: ["demo-skill", "new-skill"] });
  assert.deepEqual(failures, [
    "claude-haiku-5-5 / new-skill: no results",
    "ollama:llama3.1:8b / new-skill: no results",
    "ollama:qwen2.5-coder:7b / new-skill: no results",
  ]);
  assert.deepEqual(skillsWithEvals(SKILLS), ["demo-skill", "other-skill"]);
});

test("main exit codes and messages", () => {
  const dir = mkdtempSync(path.join(os.tmpdir(), "eval-gate-test-"));
  try {
    const out = [];
    const err = [];
    const io = { log: (l) => out.push(l), error: (l) => err.push(l) };
    const good = path.join(dir, "good.json");
    writeFileSync(good, JSON.stringify(passing()));
    assert.equal(main([good, "--skills", SKILLS], io), 0);
    assert.match(out.join("\n"), /^gate: OK .*judge claude-sonnet-5-5, 3 targets\)$/);

    const bad = passing();
    bad.targets["claude-haiku-5-5"]["demo-skill"] = cell(0.7, 0.75);
    const badFile = path.join(dir, "bad.json");
    writeFileSync(badFile, JSON.stringify(bad));
    assert.equal(main([badFile], io), 1);
    const text = err.join("\n");
    assert.match(text, /gate: FAILED for .*bad\.json \(2 problems\)/);
    assert.match(text, /  - claude-haiku-5-5 \/ demo-skill: with_skill 70\.0% is below the 80\.0% minimum/);
    assert.match(text, /  - claude-haiku-5-5 \/ demo-skill: with_skill 70\.0% is not above the baseline 75\.0%/);

    mkdirSync(path.join(dir, "skills", "new-skill", "evals"), { recursive: true });
    writeFileSync(path.join(dir, "skills", "new-skill", "evals", "evals.json"), "{}");
    assert.equal(main([good, "--skills", path.join(dir, "skills")], io), 1);

    assert.equal(main([], io), 2);
    assert.equal(main([path.join(dir, "missing.json")], io), 2);
    writeFileSync(path.join(dir, "broken.json"), "{");
    assert.equal(main([path.join(dir, "broken.json")], io), 2);
    assert.equal(main([good, "--skills", path.join(dir, "nope")], io), 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
