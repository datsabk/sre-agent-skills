# sre-agent-skills developer tasks. Run `make help`.
SHELL := /bin/bash
SKILLS := $(sort $(notdir $(patsubst %/,%,$(wildcard skills/*/))))
LIB_FILES := lib/_ro.sh lib/_k8s.jq lib/_render.jq lib/_sanitize.jq
BATS ?= bats
TEST_BASH ?= bash
export TEST_BASH

UNIT_DIRS := $(wildcard tests/lib tests/lint tests/install tests/extras) $(wildcard $(addprefix tests/,$(SKILLS)))

.PHONY: help sync check-sync lint unit test integration record hooks sweep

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
