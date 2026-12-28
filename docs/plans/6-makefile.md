# Plan 6: A Makefile for common tasks

## Problem
- There is no Makefile. Building and installing is `scripts/build-and-sign.sh`, the verify gate is in `AGENTS.md`, and README "Running it in the background" is six hand-typed commands.
- Updating an installed copy means stopping the agent, installing, syncing by hand and reloading (`docs/manual-checks.md`, plan 5 check).

## Decisions
- **`make update` upgrades the installed copy:** build, stop the agent, install, `sync --dry-run`, then say: read it, run `thingsync sync` (`--allow-bulk` for more than 10 completions or deletions, which the dry run doesn't warn about), then `make agent-start`. Not taken: automatic restart.
- **`make deps` updates Swift packages**, then says to run `make verify` and commit `Package.resolved`.
- **No `git pull` and no `make sync`.** `agent-start` does sync at once (the plist has `RunAtLoad`), and its `help` line says so.
- **`agent-start`:** copy the plist, `launchctl enable`, stop if loaded, `bootstrap`.
- **`agent-stop`:** if not loaded, say so and succeed. Otherwise `bootout`, fail on errors, wait with a time limit until the job is gone, and say how to restart. It doesn't disable the agent, so it should load again at next login. The wait guards a race I haven't verified.
- **Guards:** `test-live` refuses while the agent is loaded; `install` warns and points to `make update`.
- **`install` calls the existing script.** `doctor` and `dry-run` use the installed binary.
- **The plist is copied as is.** It hardcodes `/Users/jsh`, so a custom `THINGSYNC_INSTALL_DIR` doesn't update the agent.
- **`SWIFT_FLAGS`** applies to every target that calls Swift directly (`--disable-sandbox` under nono).
- **GNU Make 3.81**, with `.PHONY`, `.NOTPARALLEL`, and `$(MAKE)` always alone on its recipe line.

## Cycles (one commit each, suite green at every commit)
No Swift tests cover a Makefile. Run only `help`, `build`, `test`, `verify`, `clean` for real; check agent-related targets with a fake `launchctl` on `PATH` and a temporary `HOME` (loaded, not loaded, `bootout` failing).

1. **Develop:** `help` (default), `build`, `test`, `test-live`, `verify`, `clean`, `deps`. File: `Makefile`.
2. **Install:** `install`, `doctor`, `dry-run`, `log` (follows the log file). File: `Makefile`.
3. **Agent:** `agent-start`, `agent-stop`, `agent-status` (prints "not loaded" rather than failing). File: `Makefile`.
4. **Update:** `update`. File: `Makefile`.
5. **Docs:** point README and `AGENTS.md` at the targets. Add a manual check: `make update`, sync, `agent-stop` twice, `agent-start` twice, `agent-status`; compare `delete` lines as plan 5's check does, so one run covers both. Files: `README.md`, `AGENTS.md`, `docs/manual-checks.md`.

## Tests touched by user-visible text
None.

## Deviations
