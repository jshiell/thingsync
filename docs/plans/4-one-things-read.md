# Plan 4: One Things read

## Problem
- **Things is read in several separate steps (from code).** A to-do edited or moved partway through a run can be seen half-changed.
- **Lists change before state is checked (from code).** `SyncRunner.run` creates and renames lists, then loads the state files. A corrupt file stops the run after lists have already changed.
- **`SyncRunner.run` does everything**, in about 260 lines, so it's hard to change safely.

## Decisions
- **No new type for state keys (you chose this).** It would mean editing about 8 passing tests for no change in behaviour.
- **Lists are still created before reminders are planned (you chose this).** Planning everything first had no visible benefit and a real risk of new bugs.
- **One read-only transaction covers both Things reads.** It closes as soon as both are done, even on an error, so it never spans a permission prompt or a Reminders call. An open read would hold up Things' own housekeeping. `sync` reads after the lock and before asking for Reminders access; `rebuild-state` asks first, then reads.
- **Runners keep their two loading closures**, so existing tests don't change. The first one asked for loads both; the second reuses the result.

## Before cycle 1 — done
The Things database is in WAL mode, which cycle 1's tests assume: you ran `PRAGMA journal_mode;` and it printed `wal`.

## Cycles (one commit each, suite green at every commit)
1. **Several reads, one view.** Every read in these tests uses the same `ThingsDatabase` instance, because a new connection would see new writes even if the first read never ended.
   - Red: another connection changes a to-do between two reads inside the block, and both reads agree. Read once before the other write, since the snapshot starts at the first read.
   - Guard, run for both a block that returns and a block that throws: afterwards, a write from the fixture is seen by a fresh read.
   - Add the method as a pass-through first, so the red test fails on its assertion. Wrap it in `reportingThingsErrors`. If the block threw, ignore any error from ending the transaction, so the original is reported.
   - The fixture gets an opt-in WAL mode and an update helper. Files: `ThingsDatabase.swift`, its tests and fixture.
2. **Load to-dos and projects together.** A small Core type that takes one "load both" closure, declared `@escaping @Sendable`. It holds a mutable cache, so it needs `@unchecked Sendable` (`Mutex` needs macOS 15); the comment on it should say only the cache is unchecked.
   - Red: asking for both reads once. Start from a version that calls the closure on every request.
   - Guard: nothing is read until asked.
   - `sync` and `rebuild-state` both use it, through one shared helper that wraps the closure in cycle 1's block, so `ThingsReading` doesn't change. No automated test covers this wiring (CLI only), so the audit checks it by eye.
   - Add to `docs/manual-checks.md`: install, run `sync` twice and `rebuild-state` once against the real database, expecting no `Things error:` and nothing to do on the second sync. This shows the read works on the real file, not that it is consistent.
   - Files: new `ThingsSnapshot.swift` in Core and its tests, `Thingsync.swift`, `docs/manual-checks.md`.
3. **Check state before changing lists.** Test, run with a corrupt `projects/P1.json` and again with a corrupt `inbox.json`: P1's list needs a rename, a second project has no list, and there is no Inbox list. Expect `StateError`, and no list created or renamed.
   - Move only the loading of the project and Inbox state files to just after the registry load. The loop giving each to-do its state key stays after the lists, because it needs `projectsUsingInbox` and overrides entries from the loaded files.
   - Files: `SyncRunner.swift`, `SyncRunnerIntegrationTests.swift`.
4. **Refactor: extract reading and state loading** from `run`, keeping the boundary from cycle 3. No behaviour change; the whole suite is the guard. File: `SyncRunner.swift`.
5. **Refactor: extract the list changes.** File: `SyncRunner.swift`.
6. **Refactor: extract the execute step**, taking `defer { report(failures) }` with it (guarded by `earlierFailuresArePrintedWhenAStateSaveStopsTheRun`). `run` is left as: legacy check, lock, read, project check, Reminders access, scan, load state, lists, plan, report, execute. File: `SyncRunner.swift`.
7. **Docs.**
   - `plan.md`: keep the line about `things.py`, which is still true. Add a Decisions row saying thingsync reads in one transaction.
   - README: replace the note about mixed snapshots, saying a run sees Things as it was at one moment. Don't promise that a half-made edit is never seen: whether Things saves one edit in a single commit is unverified.
   - Fix the comments in `ThingsDatabase.swift`, `SQLiteBridge.swift` and `SyncRunner.swift` that say each read is separate. The Inbox fallback stays, because closed projects still need it.

## Tests touched by user-visible text
None.

## Deviations
