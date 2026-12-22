// Unit tests for summarize.mjs against synthetic benchmark fixtures written
// in the agent-skills-eval flat workspace layout.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { END, START, buildMatrix, collectRuns, formatCell, localDate, main, renderMatrixMarkdown, rewriteReadme, summarize } from "../summarize.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SKILLS = path.join(HERE, "fixtures", "skills");

const writeJson = (file, data) => {
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, `${JSON.stringify(data, null, 2)}\n`);
};

const agg = (mean) => ({ pass_rate: { mean, stddev: 0 }, time_seconds: { mean: 1, stddev: 0 }, tokens: { mean: 100, stddev: 0 } });

/**
 * Write one target workspace: <runs>/<slug>/<skill>/{meta,benchmark}.json,
 * an eval-case-N/with_skill/grading.json per eval, and report/index.html.
 */
function writeRun(runs, slug, { target, judge = "claude-sonnet-5-5", skills, report = true }) {
  for (const [skill, { withSkill, withoutSkill, evals = 1 }] of Object.entries(skills)) {
    const dir = path.join(runs, slug, skill);
    writeJson(path.join(dir, "meta.json"), { name: skill, slug: skill, relPath: skill, target, judge, modes: ["with_skill", "without_skill"] });
    const runSummary = { with_skill: agg(withSkill) };
    if (withoutSkill !== undefined) {
      runSummary.without_skill = agg(withoutSkill);
      runSummary.delta = { pass_rate: withSkill - withoutSkill, time_seconds: 0, tokens: 0 };
    }
    writeJson(path.join(dir, "benchmark.json"), { run_summary: runSummary });
    for (let i = 0; i < evals; i++) {
      writeJson(path.join(dir, `eval-case-${i}`, "with_skill", "grading.json"), { assertion_results: [], summary: {} });
    }
  }
  if (report) {
    mkdirSync(path.join(runs, slug, "report"), { recursive: true });
    writeFileSync(path.join(runs, slug, "report", "index.html"), `<!DOCTYPE html><title>${target}</title>`);
  }
}

function fixture() {
  const dir = mkdtempSync(path.join(os.tmpdir(), "eval-summarize-test-"));
  const runs = path.join(dir, "eval-runs");
  writeRun(runs, "claude-haiku-5-5", {
    target: "claude-haiku-5-5",
    skills: { "demo-skill": { withSkill: 0.875, withoutSkill: 0.42, evals: 2 }, "other-skill": { withSkill: 1, withoutSkill: 0.5 } },
  });
  writeRun(runs, "ollama-llama3.1-8b", {
    target: "ollama:llama3.1:8b",
    skills: { "demo-skill": { withSkill: 0.5, withoutSkill: 0.25, evals: 2 } },
  });
  mkdirSync(path.join(runs, ".hidden", "x"), { recursive: true });
  const readme = path.join(dir, "README.md");
  writeFileSync(readme, `# Title\n\nIntro.\n\n${START}\nEval results will be published here with the first release.\n${END}\n\n## Contributing\n`);
  return { dir, runs, readme, out: path.join(dir, "docs", "evals") };
}

test("collectRuns reads meta.json + benchmark.json per skill and counts evals", () => {
  const f = fixture();
  try {
    const runs = collectRuns(f.runs);
    assert.deepEqual(
      runs.map((r) => [r.slug, r.target, [...r.judges], Object.keys(r.skills)]),
      [
        ["claude-haiku-5-5", "claude-haiku-5-5", ["claude-sonnet-5-5"], ["demo-skill", "other-skill"]],
        ["ollama-llama3.1-8b", "ollama:llama3.1:8b", ["claude-sonnet-5-5"], ["demo-skill"]],
      ],
    );
    assert.deepEqual(runs[0].skills["demo-skill"], { with_skill: 0.875, without_skill: 0.42, evals: 2 });
    assert.ok(runs[0].report.endsWith(path.join("claude-haiku-5-5", "report", "index.html")));
    assert.throws(() => collectRuns(path.join(f.dir, "missing")), /no eval runs/);
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});

test("summarize writes matrix.json, copies the reports and rewrites the README block", () => {
  const f = fixture();
  try {
    const res = summarize({ runs: f.runs, out: f.out, readme: f.readme, skillsRoot: SKILLS, date: "2026-12-22" });
    const matrix = JSON.parse(readFileSync(path.join(f.out, "2026-12-22", "matrix.json"), "utf8"));
    assert.deepEqual(matrix, {
      date: "2026-12-22",
      judge: "claude-sonnet-5-5",
      targets: {
        "claude-haiku-5-5": {
          "demo-skill": { with_skill: 0.875, without_skill: 0.42, evals: 2 },
          "other-skill": { with_skill: 1, without_skill: 0.5, evals: 1 },
        },
        "ollama:llama3.1:8b": {
          "demo-skill": { with_skill: 0.5, without_skill: 0.25, evals: 2 },
        },
      },
    });
    assert.deepEqual(res.matrix, matrix);
    for (const slug of ["claude-haiku-5-5", "ollama-llama3.1-8b"]) {
      assert.ok(existsSync(path.join(f.out, "2026-12-22", `${slug}.html`)), `${slug}.html copied`);
    }
    assert.deepEqual(res.warnings, []);
    assert.equal(res.readmeChanged, true);

    const readme = readFileSync(f.readme, "utf8");
    assert.ok(readme.startsWith("# Title\n\nIntro.\n\n<!-- EVAL-MATRIX:START -->\n"));
    assert.ok(readme.endsWith("<!-- EVAL-MATRIX:END -->\n\n## Contributing\n"));
    assert.doesNotMatch(readme, /first release/);
    assert.match(readme, /Latest eval run: \*\*2026-12-22\*\*, graded by `claude-sonnet-5-5`/);
    assert.match(readme, /\n\| Skill \| `claude-haiku-5-5` \| `ollama:llama3\.1:8b` \|\n\| --- \| --- \| --- \|\n/);
    assert.match(readme, /\n\| `demo-skill` \| 88% \(baseline 42%\) \| 50% \(baseline 25%\) \|\n/);
    assert.match(readme, /\n\| `other-skill` \| 100% \(baseline 50%\) \| n\/a \|\n/);
    assert.match(readme, /\[claude-haiku-5-5\]\(docs\/evals\/2026-12-22\/claude-haiku-5-5\.html\)/);
    assert.match(readme, /\[ollama:llama3\.1:8b\]\(docs\/evals\/2026-12-22\/ollama-llama3\.1-8b\.html\)/);
    assert.match(readme, /\[matrix\.json\]\(docs\/evals\/2026-12-22\/matrix\.json\)/);

    // Idempotent: a second run leaves the README as it is.
    const again = summarize({ runs: f.runs, out: f.out, readme: f.readme, skillsRoot: SKILLS, date: "2026-12-22" });
    assert.equal(again.readmeChanged, false);
    assert.equal(readFileSync(f.readme, "utf8"), readme);
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});

test("summarize warns about partial runs, stale skills and missing reports", () => {
  const f = fixture();
  try {
    writeRun(f.runs, "claude-haiku-5-5", { target: "claude-haiku-5-5", skills: { "gone-skill": { withSkill: 1, withoutSkill: 0 } } });
    writeRun(f.runs, "ollama-qwen2.5-coder-7b", {
      target: "ollama:qwen2.5-coder:7b",
      skills: { "demo-skill": { withSkill: 0.5, withoutSkill: 0.5, evals: 1 } },
      report: false,
    });
    const res = summarize({ runs: f.runs, out: f.out, readme: f.readme, skillsRoot: SKILLS, date: "2026-12-22" });
    assert.ok(res.warnings.some((w) => /claude-haiku-5-5 \/ gone-skill: no such skill/.test(w)));
    assert.ok(res.warnings.some((w) => /ollama:qwen2\.5-coder:7b \/ demo-skill: 1 of 2 evals ran/.test(w)));
    assert.ok(res.warnings.some((w) => /ollama:qwen2\.5-coder:7b: no HTML report/.test(w)));
    assert.doesNotMatch(readFileSync(f.readme, "utf8"), /\[ollama:qwen2\.5-coder:7b\]\(/);
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});

test("summarize scrubs the home directory from published reports", () => {
  const f = fixture();
  try {
    writeFileSync(path.join(f.runs, "claude-haiku-5-5", "report", "index.html"), `<code>${os.homedir()}/work/eval-runs</code>`);
    const res = summarize({ runs: f.runs, out: f.out, readme: f.readme, skillsRoot: SKILLS, date: "2026-12-22" });
    const html = readFileSync(path.join(f.out, "2026-12-22", "claude-haiku-5-5.html"), "utf8");
    assert.equal(html, "<code>~/work/eval-runs</code>");
    assert.ok(res.warnings.some((w) => /home directory/.test(w)));
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});

test("a README without the markers fails before anything is written", () => {
  const f = fixture();
  try {
    writeFileSync(f.readme, "# No markers here\n");
    assert.throws(() => summarize({ runs: f.runs, out: f.out, readme: f.readme, skillsRoot: SKILLS, date: "2026-12-22" }), /must contain/);
    assert.equal(existsSync(path.join(f.out, "2026-12-22")), false);
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});

test("buildMatrix refuses mixed judges and duplicate targets", () => {
  const run = (target, judge, slug = target) => ({ slug, target, judges: new Set([judge]), skills: { s: { with_skill: 1, without_skill: 0, evals: 1 } } });
  assert.throws(() => buildMatrix([run("a", "j1"), run("b", "j2")], "2026-12-22"), /more than one judge \(j1, j2\)/);
  assert.throws(() => buildMatrix([run("a", "j"), run("a", "j", "a-copy")], "2026-12-22"), /two workspaces hold results for a/);
  assert.deepEqual(Object.keys(buildMatrix([run("b", "j"), run("a", "j")], "2026-12-22").targets), ["a", "b"]);
});

test("formatCell", () => {
  assert.equal(formatCell({ with_skill: 0.875, without_skill: 0.42 }), "88% (baseline 42%)");
  assert.equal(formatCell({ with_skill: 1, without_skill: 0 }), "100% (baseline 0%)");
  assert.equal(formatCell({ with_skill: 0.6, without_skill: null }), "60%");
  assert.equal(formatCell(undefined), "n/a");
  assert.equal(formatCell({ with_skill: null, without_skill: 0.1 }), "n/a");
});

test("rewriteReadme replaces only the marked block and needs both markers in order", () => {
  const text = `a\n${START}\nold\nlines\n${END}\nb\n`;
  assert.equal(rewriteReadme(text, "NEW"), `a\n${START}\nNEW\n${END}\nb\n`);
  assert.throws(() => rewriteReadme("no markers", "x"), /must contain/);
  assert.throws(() => rewriteReadme(`${END}\n${START}`, "x"), /must contain/);
});

test("renderMatrixMarkdown without links still renders the table", () => {
  const md = renderMatrixMarkdown({ date: "2026-12-22", judge: "j", targets: { t: { s: { with_skill: 0.5, without_skill: 0.5, evals: 1 } } } });
  assert.match(md, /\| `s` \| 50% \(baseline 50%\) \|/);
  assert.doesNotMatch(md, /Reports:/);
});

test("localDate is YYYY-MM-DD in local time", () => {
  assert.equal(localDate(new Date(2026, 0, 5, 23, 30)), "2026-01-05");
});

test("main: bad date and missing runs exit 1; bad flag exits 2", () => {
  const f = fixture();
  try {
    const sink = { log: () => {}, error: () => {} };
    const args = ["--runs", f.runs, "--out", f.out, "--readme", f.readme, "--skills", SKILLS];
    assert.equal(main([...args, "--date", "22-12-2026"], sink), 1);
    assert.equal(main(["--runs", path.join(f.dir, "none"), "--out", f.out, "--readme", f.readme], sink), 1);
    assert.equal(main(["--nope"], sink), 2);
    assert.equal(main([...args, "--date", "2026-12-22"], sink), 0);
    assert.ok(existsSync(path.join(f.out, "2026-12-22", "matrix.json")));
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
});
