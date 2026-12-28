# Manual checks

Checks only a person can do, on the real Mac. Mark one verified only with evidence.

## Plan 1: safe list ownership (`docs/plans/1-safe-list-ownership.md`)

Keep the launch agent off until the last check.

### 1. Registry has no shared or stolen lists — verified 2026-12-27
- **Evidence:** the user checked the registry and found no two projects sharing a `calendar_id`, and confirmed every list they made by hand is still there under its own name. The dry run below was not needed for this.
- **Steps:** open `~/.local/state/thingsync/_projects.json`. Look for two projects with the same `calendar_id`, and for a project whose `calendar_id` is a list you made yourself.
- **If a project has taken one of your lists:** rename the list back in Reminders first, remove that project's entry from the file, then run `thingsync sync --dry-run`.
- **Expected:** each project has its own list. In the dry run, a removed project shows `create_list` or `adopt_list`, never your own list.

### 2. Each flag lifts only its own gate — verified 2026-12-27
- **Evidence:** the user reported on 2026-12-28 that this was done the day before.
The command line itself has no automated tests.
- **Steps:** with a finished project whose list still exists, run `thingsync sync --dry-run`, then again with `--allow-bulk`, then with `--allow-list-deletion`. Repeat without `--dry-run`. Run `thingsync sync --yes` too.
- **Expected:** `--allow-bulk` alone still refuses to delete the list. `--allow-list-deletion` alone deletes it only if no more than 10 reminders are being closed. `--yes` is rejected as an unknown option.

### 3. The process exits after a hung call — verified 2026-12-27
- **Evidence:** the user reported on 2026-12-28 that this was done the day before.
Unverified: that a run ends promptly while a Reminders call is still stuck.
- **Steps:** run `thingsync sync` from a terminal app that has Full Disk Access but has never been asked for Reminders access (without Full Disk Access it fails on the Things database before the prompt), and leave the permission prompt unanswered for two minutes.
- **Expected:** it reports `timed out waiting for the Reminders permission prompt`, returns to the shell, and a second `thingsync sync` is not told another run holds the lock.

### 4. Rollout — verified 2026-12-27
- **Evidence:** the user's dry run of the new version planned 4 new lists. `/tmp/thingsync.log` then showed 8 agent runs, each ending `215 skip (215 unchanged)`, with no `create` lines or errors, so a sync outside the agent had already made those lists. `launchctl print` showed `runs = 8`, `last exit code = 0`, and `sync` as the only argument. The installed binary has the new flags and no `--yes`.
- **Steps:** follow README § "Running it in the background": install the binary and plist together, dry run, sync by hand, then enable and load the agent. Wait five minutes.
- **Expected:** `/tmp/thingsync.log` ends with a clean run, and `launchctl print gui/$(id -u)/org.infernus.thingsync.sync` shows `last exit code = 0`.

## Plan 2: trustworthy background runs (`docs/plans/2-trustworthy-background-runs.md`)

### 1. The agent writes timed lines to the new log — verified 2026-12-27
- **Evidence:** `~/Library/Logs/thingsync.log` held `11:51` and `11:56` lines, both `nothing to do (214 unchanged)`, with no `keep` lines. `launchctl print` showed `runs = 2`, `last exit code = 0`, a 300-second interval and that log path. The installed binary matched the release build of `42394c0`. `/tmp/thingsync.log` was still there.
- **Note:** a build of `main` now includes plan 3. Follow plan 3's install check below, and check this at its last step.
- **Steps:** install the new binary and plist together (`./scripts/build-and-sign.sh`, then copy the plist to `~/Library/LaunchAgents/`), run `launchctl bootout gui/$(id -u)/org.infernus.thingsync.sync` and bootstrap it again. Wait five minutes, then delete `/tmp/thingsync.log`.
- **Expected:** `~/Library/Logs/thingsync.log` has two timed summary lines, one from loading and one five minutes later, with no `keep` lines.

### 2. `doctor` without Full Disk Access says so — verified 2026-12-27
- **Evidence:** the user reported on 2026-12-28 that this was done the day before.
- **Steps:** run `thingsync doctor` from a terminal that does not have Full Disk Access.
- **Expected:** the Things database line names Full Disk Access, not "launch Things once". macOS might show a permission prompt instead of failing; record which.

### 3. A failed save is undone in memory — verified 2026-12-27
- **Evidence:** the user reported on 2026-12-28 that this was done the day before.
Unverified: no automated test covers the `rollback()` after a failed EventKit save.
- **Steps:** none that reliably make EventKit refuse a save. If a log shows `Failed to update`, `move` or `complete`, check the next run's lines for that to-do.
- **Expected:** the next run retries it and leaves the reminder matching Things.

## Plan 3: keep the mirror correct (`docs/plans/3-keep-the-mirror-correct.md`)

### 1. Install the version with stamped links — verified 2026-12-27
- **Evidence:** the user confirmed `0 stranded`, a dry run of only `link` updates (apart from new to-dos), a first sync with no failures, a second with no changes, and the ticked and renamed reminders put back.
Stop the agent first (`launchctl bootout gui/$(id -u)/org.infernus.thingsync.sync`), and leave it off until the last step. Don't delete state files or run `rebuild-state` between installing and the first full sync.
- **Steps:**
  1. Sync once with the installed old version, with no errors. Keep a copy of the old binary (`cp ~/.local/bin/thingsync ~/thingsync.old`).
  2. Run `swift scripts/find-stranded-reminders.swift` (read-only). Close each reminder listed, or remove its link if you made it.
  3. Run the live tests: `THINGSYNC_LIVE=1 swift test --filter ThingsyncAdaptersTests`.
  4. Install, then `thingsync sync --dry-run`.
  5. `thingsync sync`, then again.
  6. Tick and rename a reminder, sync, then load the agent.
- **Expected:** step 2 ends `0 stranded` once dealt with. Step 4 shows an `update` naming `link` for every existing reminder, and no `create` except for to-dos added since step 1; stop if it shows more. The first sync has no failures and the second changes nothing. In step 6 both edits are put back.

### 2. The live tests pass against EventKit — verified 2026-12-27
- **Evidence:** the user ran them at `66d4bbd`; all 56 adapter tests passed, including the live restore, reopen and repeat ones.
They create and delete their own temporary lists, so the agent must be off.
- **Steps:** as in step 3 above.
- **Expected:** all pass, including putting back a 09:30 due time with an alarm and a repeat, reopening a ticked reminder, and completing a repeating one leaving nothing open.

## Plan 4: one Things read (`docs/plans/4-one-things-read.md`)

### 1. Both commands read the real Things database — verified 2026-12-27
- **Evidence:** the user installed `f2f91ce`; two syncs each ended `nothing to do (213 unchanged)`, and `rebuild-state` recovered 213 mappings across 16 lists, with no `Things error:`.
Unverified: no automated test covers how the commands use the single read. This shows it works on the real file, not that what it reads is consistent.
- **Steps:** `launchctl bootout gui/$(id -u)/org.infernus.thingsync.sync`, install with `./scripts/build-and-sign.sh`, run `thingsync sync` twice and `thingsync rebuild-state` once, then `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.infernus.thingsync.sync.plist`.
- **Expected:** no `Things error:`, and the second sync has nothing to do.

## Plan 5: hold back to-dos until their start date (`docs/plans/5-hold-back-future-todos.md`)

### 1. Only future to-dos are deleted — verified 2026-12-28
- **Evidence:** the user ran it: to-dos with a future start date were deleted, including "Cancel Economist". They also ran plan 6's check, which includes these expected results, and reported it as expected.
Unverified: that Someday to-dos have no future start date in the Things database.
- **Steps:** `launchctl bootout gui/$(id -u)/org.infernus.thingsync.sync`, install with `./scripts/build-and-sign.sh`, and run `thingsync sync --dry-run`. Compare every `delete` line with Upcoming in Things. Then run `thingsync sync` (with `--allow-bulk` if refused), sync again, and `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.infernus.thingsync.sync.plist`.
- **Expected:** "Cancel Economist" is deleted, along with only other to-dos that have a future start date. Someday to-dos stay. The second sync has nothing to do.

## Plan 6: Makefile (`docs/plans/6-makefile.md`)

### 1. Upgrade and agent targets work on the real Mac — verified 2026-12-28
- **Evidence:** the user ran the steps and reported the results as expected.
Unverified: the targets have only run against a fake `launchctl`. This also covers plan 5's check if you compare the `delete` lines as it describes.
- **Steps:** run `make update`. Compare every `delete` line with Upcoming in Things, then run `thingsync sync` (with `--allow-bulk` if refused). Run `make agent-stop` twice, `make agent-start` twice, `make agent-status`, then `make log`.
- **Expected:** `update` leaves the agent stopped. The second `agent-stop` says it is not loaded, and neither `agent-start` fails. `agent-status` shows the job, and the log ends with a clean run. Plan 5's expected results hold too.
