# Plan 4: One Things read

## Problem
- **Things is read in several separate steps (from code).** A to-do edited or moved partway through a run can be seen half-changed.
- **Lists change before state is checked (from code).** `SyncRunner.run` creates and renames lists, then loads the state files. A corrupt file stops the run after lists have already changed.
- **`SyncRunner.run` does everything**, in about 230 lines, so it's hard to change safely.

## Decisions
- **No new type for state keys (you chose this).** It would mean editing about 8 passing tests for no change in behaviour.
- **Lists are still created before reminders are planned (you chose this).** Planning everything first had no visible benefit and a real risk of new bugs.
- **One read-only transaction covers both Things reads.** It starts after the lock and closes before Reminders is touched, even on an error. `sync` can wait two minutes for a permission prompt, and an open read would hold up Things' own housekeeping.
- **Runners keep their two loading closures**, so existing tests don't change. The first one asked for loads both; the second reuses the result.

## Before cycle 1 (yours)
Confirm the Things database is in WAL mode, which cycle 1's test assumes. It should print `wal`. If it doesn't, stop and rethink this plan, because an open read would briefly block Things' own writes:
`sqlite3 -readonly ~/Library/Group\ Containers/JLMPQHK86H.com.culturedcode.ThingsMac/ThingsData-*/Things\ Database.thingsdatabase/main.sqlite "PRAGMA journal_mode;"`

## Cycles (one commit each, suite green at every commit)
1. **Several reads, one view.** Tests: another connection changes a to-do between two reads inside the block, and both reads agree. Guard: after the block throws, a fresh read sees a new write. Add the method as a pass-through first, so the test fails on its assertion. The fixture gets an opt-in WAL mode and an update helper. Files: `ThingsDatabase.swift`, its tests and fixture.
2. **Load to-dos and projects together.** Tests on a small Core type that takes one "load both" closure: nothing is read until asked, and asking for both reads once. The CLI wraps that closure in cycle 1's block, so `ThingsReading` doesn't change. The new type is captured by `@Sendable` closures, so it needs `@unchecked Sendable`, as `ThingsDatabase` has. Files: new `ThingsSnapshot.swift` in Core and its tests, `Thingsync.swift`.
3. **Check state before changing lists.** Test: with a corrupt state file, no list is created or renamed. Files: `SyncRunner.swift`, `SyncRunnerIntegrationTests.swift`.
4. **Refactor: extract reading and state loading** from `run`. No behaviour change; the whole suite is the guard. File: `SyncRunner.swift`.
5. **Refactor: extract list changes and the final execute step**, leaving `run` as lock, read, lists, plan, report, execute. File: `SyncRunner.swift`.
6. **Docs.** `plan.md`, the README's note about mixed snapshots, and the comments in `ThingsDatabase.swift`, `SQLiteBridge.swift` and `SyncRunner.swift` that say each read is separate. The Inbox fallback stays, because closed projects still need it.

## Tests touched by user-visible text
None.

## Deviations
