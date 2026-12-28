SHELL = /bin/sh
MAKEFLAGS += --no-print-directory

# Extra flags for direct swift calls, e.g. SWIFT_FLAGS=--disable-sandbox under nono.
SWIFT_FLAGS ?=

AGENT := gui/$(shell id -u)/org.infernus.thingsync.sync
# Same default as scripts/build-and-sign.sh.
INSTALL_DIR = $(or $(THINGSYNC_INSTALL_DIR),$(HOME)/.local/bin)
LOG = $(HOME)/Library/Logs/thingsync.log
PLIST = org.infernus.thingsync.sync.plist
AGENT_DIR = $(HOME)/Library/LaunchAgents
# Seconds to wait for a stopped agent to go.
STOP_TRIES = 10
RESTART_HINT = 'make agent-start' restarts it.

.PHONY: help build test test-live verify clean deps install doctor dry-run log agent-start agent-stop agent-status update
.NOTPARALLEL:

help: ## List the targets
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-14s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

build: ## Build the release binary
	swift build $(SWIFT_FLAGS) -c release

test: ## Run the tests
	swift test $(SWIFT_FLAGS)

test-live: ## Run the tests against real Things and Reminders (agent must be stopped)
	@if launchctl print $(AGENT) >/dev/null 2>&1; then \
		echo "The agent is loaded. Stop it before running the live tests." >&2; exit 1; \
	fi
	THINGSYNC_LIVE=1 swift test $(SWIFT_FLAGS) --filter ThingsyncAdaptersTests

verify: build test ## Build and test (the verify gate)

clean: ## Delete build artefacts
	swift package $(SWIFT_FLAGS) clean

deps: ## Update Swift package dependencies
	swift package $(SWIFT_FLAGS) update
	@echo "Now run 'make verify', then commit Package.resolved if it changed."

install: ## Build, sign and install the binary
	@if launchctl print $(AGENT) >/dev/null 2>&1; then \
		echo "Warning: the agent is loaded and will run this build within five minutes. 'make update' checks it first." >&2; \
	fi
	./scripts/build-and-sign.sh

doctor: ## Check permissions with the installed binary
	"$(INSTALL_DIR)/thingsync" doctor

dry-run: ## Print what the installed binary would sync, writing nothing
	"$(INSTALL_DIR)/thingsync" sync --dry-run

log: ## Follow the agent's log
	tail -F "$(LOG)"

agent-start: ## Install the plist and (re)load the agent, which syncs at once
	mkdir -p "$(AGENT_DIR)"
	cp $(PLIST) "$(AGENT_DIR)/"
	launchctl enable $(AGENT)
	$(MAKE) agent-stop RESTART_HINT=
	launchctl bootstrap gui/$(shell id -u) "$(AGENT_DIR)/$(PLIST)"

agent-stop: ## Unload the agent until the next login or agent-start
	@if ! launchctl print $(AGENT) >/dev/null 2>&1; then \
		echo "Agent not loaded."; \
	else \
		launchctl bootout $(AGENT) || exit 1; \
		tries=0; \
		while launchctl print $(AGENT) >/dev/null 2>&1; do \
			tries=$$((tries + 1)); \
			if [ $$tries -ge $(STOP_TRIES) ]; then echo "Agent still loaded after bootout." >&2; exit 1; fi; \
			sleep 1; \
		done; \
		echo "Agent stopped. $(RESTART_HINT)"; \
	fi

agent-status: ## Show the agent's state
	@launchctl print $(AGENT) 2>/dev/null || echo "Agent not loaded."

update: ## Build, stop the agent, install and dry run; you then sync and restart
	$(MAKE) build
	$(MAKE) agent-stop
	$(MAKE) install
	$(MAKE) dry-run
	@echo
	@echo "Read the plan above. Then run 'thingsync sync' (more than 10 completions or deletions"
	@echo "needs --allow-bulk, which the dry run doesn't warn about), then 'make agent-start'."
