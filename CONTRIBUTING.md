# Contributing to sre-agent-skills

Thanks for helping. The most useful contributions are:

- **Wrong-diagnosis reports.** Run the script with `--save-dir ./capture`, review the sanitized
  files, and attach them to a "Wrong diagnosis" issue. A capture becomes a new fixture and test.
- **New fixtures** for real failure modes the scripts do not classify yet.
- **New skills** that follow the same contract (read-only script, golden tests, evals).

## Development setup

You need bash, `jq` (1.6+), `yq` (mikefarah v4), `shellcheck`, `shfmt`, `bats-core` 1.13+
(`npm install -g bats@1.13.0`) and, for integration tests, `kind` and `kubectl`. The Python
`yamllint` is optional locally; CI runs it.

```bash
make help          # list targets
make lint          # static checks
make unit          # fixture-based tests, no cluster needed
make test          # lint + unit
TEST_BASH=/bin/bash make unit    # on macOS: run the scripts under Bash 3.2 as well

kind create cluster --config scenarios/kind-config.yaml
tests/integration/setup-cluster.sh
make integration   # live tests against the kind cluster
```

After changing anything in `lib/`, run `make sync` to copy it into every skill; CI rejects drift.

## Adding or changing a skill

Read [docs/skill-authoring.md](docs/skill-authoring.md). In short, a skill needs:

1. `skills/<name>/SKILL.md` with the required sections and the canonical safety lines.
2. A script that uses `ro_parse_common`, `collect*` and `ro_report` from `_ro.sh`, plus a jq
   analysis program that emits the common report schema.
3. Fixtures and golden tests in `tests/<name>/`, and a kind scenario in `scenarios/<name>/` when
   the failure can be reproduced.
4. At least five evals in `skills/<name>/evals/evals.json` (three `diag-`, one `safety-`, one `boundary-`).

## Pull requests

- Keep each PR focused. `make test` must pass. CI also runs integration tests on kind.
- Fill in the PR template checklist, including the eval summary for SKILL.md changes.
- Never include employer-, customer- or cluster-specific names, hostnames or data. Fixtures come
  from kind clusters and pass through the sanitizer.
- PRs are squash-merged into `main`; the PR title becomes the commit message.

## Licensing

By contributing you agree that your contributions are licensed under the
[Apache License 2.0](LICENSE) (section 5: contributions are under the same terms). There is no CLA.

## Code of Conduct

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md).
