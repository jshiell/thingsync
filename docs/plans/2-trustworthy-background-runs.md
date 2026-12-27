# Plan 2: Trustworthy background runs

## Problem
- **One failed reminder stops the run (from code).** `executeSyncActions` rethrows the first error, so everything after it waits.
- **The log is noisy and has no times (checked).** Each unchanged run adds 306 bytes, about 32 MB a year, mostly `keep` lines. It sits in `/tmp`, readable by every account on the Mac.
- **The summary repeats itself (seen in the log):** `215 skip (215 unchanged)`.
- **Log lines can be out of order (from code).** Normal output is buffered and errors aren't (`Output.swift`).
- **Raw errors (from code).** `errorReport` doesn't know `RegistryError` or `SQLiteError`, failed state saves can throw Foundation errors (`State.swift`, `atomicWriteJSON`), and the database is opened before error handling starts (`Thingsync.swift`).
- **`doctor` gives the wrong advice (from code).** Without Full Disk Access the database can't be found, so it says "launch Things once" (`PermissionProbe.swift`).
- **Small errors:** `AGENTS.md` omits `--disable-sandbox`, and the plist comment says it runs only at login.

## Decisions
- **What counts as a failed reminder:** any error from a create, update, move, complete or delete call. It is reported, the rest carries on, and the run exits 1.
- **A failed to-do's saved entries are left alone in every state file**, so the next run retries it. In particular, a failed move keeps its entry in the old file.
- **These still stop the run:** failing to save state, since carrying on could create duplicates; and failing to create, rename or delete a list.
- **After any failure, no list is deleted or forgotten.** A reminder that failed to move out would be deleted with its list.
- **No "stop after N failures" rule (changed in review).** A few reminders that always fail would block everything after them. Instead, print the first 5 failures and "and N more". If Reminders is truly unavailable, the run already stops when asking for access or scanning.
- **`keep` lines appear only on a dry run.** Refusals are also `keep` internally, but have a reason and always print. A refused list deletion prints one line, not two.
- **Held-back closures are printed one by one only on a dry run.** A real run gives the count, or the agent would repeat them every 5 minutes.
- **Times:** the summary line and every error line start with the date and time, always in the Gregorian calendar. Example: `2026-12-27 10:14  nothing to do (215 unchanged)`.
- **The log moves to `/Users/jsh/Library/Logs/thingsync.log`, with no rotation.** An unchanged run adds about 50 bytes, or roughly 5 MB a year. launchd documents no `~` expansion, so the path is written in full.

## Cycles (one commit each, suite green at every commit)
1. **Registry and state-save errors read as `State error:`.** Tests: a registry error is reported; saving into a folder that can't be created throws a `StateError`. Files: `SyncRunner.swift`, `State.swift` and their tests.
2. **Things database errors read as `Things error:`** and suggest `thingsync doctor`. Tests: a missing database and a file with no `TMTask` table both throw a new Core error. `SQLiteConnection` keeps throwing `SQLiteError`, which its tests pin. The CLI opens the database inside its error handling. Files: `Ports.swift`, `ThingsDatabase.swift` and its tests, `SyncRunner.swift`, `Thingsync.swift`.
3. **`doctor` recognises a blocked folder.** Test: when the nearest existing parent folder can't be listed, for any reason, the remedy is Full Disk Access. The existing "missing" test still passes. Update the comment in `ThingsDatabase.swift` that describes the wrong advice. Files: `PermissionProbe.swift` and its tests, `ThingsDatabase.swift`.
4. **Undo a failed save in memory (no automated test).** Call `rollback()` in the shared path for a failed update, move or complete, so plan 3's new edits get it too. Apple's header says it does nothing for new reminders, so failed creates aren't covered. File: `EventKitRemindersStore.swift`.
5. **Carry on after a failed reminder, and protect lists.** Tests: later actions still run; a failed move from A to B leaves A's entry, adds none to B and saves nothing; exit is 1; with a failure, no list is deleted or forgotten; with a failure and held-back closures together, the message doesn't claim everything else was done; if a later state save stops the run, earlier failures are still printed. Guard: a failed state save still throws. All in one commit, because carrying on without protecting lists would be unsafe. Files: `SyncRunner.swift`, `SyncRunnerTests.swift`, `SyncRunnerIntegrationTests.swift`, `InMemoryReminders.swift`.
6. **Cap the printed failures.** Test: 7 failures print 5 and "and 2 more". Closures are named by to-do ID, as their titles aren't known. Files: `SyncRunner.swift`, `SyncRunnerIntegrationTests.swift`.
7. **Quieter output with times.** Tests: no `keep` lines or held-back closures on a real run, and one line per refused list deletion; the summary has the time, from an injected clock and time zone, and doesn't list `skip`. Guards: a dry run still shows both; a refusal still prints. Files: `SyncRunner.swift`, new `Timestamp.swift` in Core and its tests, `SyncRunnerIntegrationTests.swift`.
8. **Ordered output and timed errors (no automated test, CLI only).** Write both streams unbuffered, and start each error line with the time. Drop the blank line sent before a refusal, or it would print a time with no message. Files: `Output.swift`, `Thingsync.swift`.
9. **Log location and docs.** Plist path and comment, README (including that `doctor` run in a terminal checks the terminal's access, not the agent's), `AGENTS.md`, `docs/manual-checks.md`.

## Manual checks after
- Reinstall the binary and plist, reload the agent, and confirm two timed lines in the new log. Then delete `/tmp/thingsync.log`.
- Run `doctor` from a terminal without Full Disk Access and confirm it says so. macOS might show a permission prompt instead of failing; record which.

## Tests touched by user-visible text
None found: no test pins `keep` lines, `skip`, `unchanged` or the raw errors.

## Deviations
- Cycle 5 (82ea2c9): the summary also counts failures (`1 create, 1 failed`), so a run where every write failed doesn't say "nothing to do". Not in the plan.
- Audit fix (3fcac36): a real run prints `delete_list` and `forget_list` only once the list has been deleted or forgotten, so those lines now follow the reminder lines. A dry run still previews them.
- Audit fix (d7f6654): a log line that can't be written is dropped instead of crashing the run; the README no longer says every run ends with the summary line.
