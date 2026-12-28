SHELL = /bin/sh
MAKEFLAGS += --no-print-directory

# Extra flags for direct swift calls, e.g. SWIFT_FLAGS=--disable-sandbox under nono.
SWIFT_FLAGS ?=

AGENT := gui/$(shell id -u)/org.infernus.thingsync.sync

.PHONY: help build test test-live verify clean deps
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
