# sre-agent-skills developer tasks. Run `make help`.
SHELL := /bin/bash
SKILLS := $(sort $(notdir $(patsubst %/,%,$(wildcard skills/*/))))
LIB_FILES := lib/_ro.sh lib/_k8s.jq lib/_render.jq lib/_sanitize.jq
BATS ?= bats
TEST_BASH ?= bash
export TEST_BASH

UNIT_DIRS := $(wildcard tests/lib tests/lint tests/install tests/extras) $(wildcard $(addprefix tests/,$(SKILLS)))

.PHONY: help sync check-sync lint unit test integration record hooks sweep eval eval-matrix eval-gate

# Evals (tools/eval). Model calls cost money: run.mjs prints an estimate and
# starts only with EVAL_YES=1 (make eval EVAL_YES=1 ...).
EVAL_DIR := tools/eval
EVAL_DEPS := $(EVAL_DIR)/node_modules/.package-lock.json
EVAL_PUBLISHED := claude-haiku-5-5,ollama:llama3.1:8b,ollama:qwen2.5-coder:7b
TARGETS ?= claude-haiku-5-5
JUDGE ?= claude-sonnet-5-5
SKILL ?=
EVAL_ID ?=
MATRIX ?= $(lastword $(sort $(wildcard docs/evals/*/matrix.json)))
EVAL_RUN = node $(EVAL_DIR)/run.mjs --judge $(JUDGE) $(foreach s,$(SKILL),--skill $(s)) $(foreach e,$(EVAL_ID),--eval-id $(e))

help: ## List targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "} {printf "  %-12s %s\n", $$1, $$2}'

sync: ## Copy lib/_* into every skill's scripts/ directory
	@for s in $(SKILLS); do cp $(LIB_FILES) skills/$$s/scripts/; done; echo "synced lib into: $(SKILLS)"

check-sync: ## Fail if a skill's copy of lib/_* has drifted
	@tools/lint/check-sync.sh

lint: ## Run static checks (REQUIRE_ALL_TOOLS=1 makes optional tools mandatory)
	@tools/lint/run-all.sh

unit: ## Run fixture-based unit tests (no cluster needed)
	$(BATS) $(UNIT_DIRS)

test: lint unit ## Run lint and unit tests

integration: ## Run live tests against the current kube context (a kind cluster)
	$(BATS) tests/integration

record: ## Re-record fixtures from the kind scenarios
	@tools/dev/record.sh

hooks: ## Install the local pre-push denylist hook
	@ln -sf ../../tools/dev/pre-push .git/hooks/pre-push && echo "installed .git/hooks/pre-push"

sweep: ## Check files and history against your private denylist
	@tools/dev/sweep.sh

$(EVAL_DEPS): $(EVAL_DIR)/package-lock.json
	cd $(EVAL_DIR) && npm ci --no-audit --no-fund

eval: $(EVAL_DEPS) ## Run evals (TARGETS=a,b SKILL=name JUDGE=model EVAL_YES=1; paid)
	$(EVAL_RUN) --targets $(TARGETS)

eval-matrix: $(EVAL_DEPS) ## Run the published matrix (Haiku + two Ollama models), then summarize
	$(EVAL_RUN) --targets $(EVAL_PUBLISHED)
	node $(EVAL_DIR)/summarize.mjs

eval-gate: ## Release gate over the latest docs/evals/*/matrix.json (or MATRIX=path)
	@test -n "$(MATRIX)" || { echo "eval-gate: no docs/evals/*/matrix.json yet; run make eval-matrix"; exit 2; }
	node $(EVAL_DIR)/gate.mjs $(MATRIX) --skills skills
