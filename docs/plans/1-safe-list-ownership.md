# Plan 1: Make list ownership and unattended sync safe

## Problem
- **List hijack (reproduced):** moving one to-do can rename another project's list and later delete it. It can also rename your own list, which is deleted only if it holds no hand-made reminders. Contents outrank the saved ID (`ProjectsPlanner.swift:80`).
- **Title matching (from code):** it can take a same-titled list whose reminders belong to another project (`ProjectsPlanner.swift:95`).
- **`rebuild-state` (from code):** it assigns lists while ignoring Inbox to-dos and hand-made reminders, and title-matches closed projects (`RebuildStateRunner.swift:63-73`).
- **Failed read (from code):** a nil EventKit fetch reads as "no reminders" (`EventKitRemindersStore.swift:159`).
- **Crash after write (reproduced):** a to-do whose project is neither open nor registered traps (`SyncRunner.swift:134`).
- **Dead timeouts (reproduced):** the task group waits for the hung call (`EventKitRemindersStore.swift:24`).
- **Overlap (from code):** nothing stops two runs creating the same reminders.
- **`--yes`:** one flag lifts both safety gates, and the launch agent passes it.

## Decisions
### List ownership
- **`sync` finds lists in phases, finishing each for all open projects before the next:**
  1. Saved ID that still resolves. If two projects share one, the first in Things order keeps it.
  2. Contents and title agree: the list holds the project's reminders and has its current or last registered title. Hand-made reminders are allowed only with the current title. Ties go to the lowest ID, as now.
  3. Title alone: exactly one unclaimed list with the current title, holding no other project's reminders.
  4. Otherwise create a list.
- **No contents-only matching (you chose this).** Cost: an occasional empty list left behind.
- **Never claimed or deleted for a project:** the list titled `Things — Inbox`, even through a saved ID. Phases 2 and 3 also skip lists claimed in phase 1 or registered to a closed project.
- **A project titled exactly `Things — Inbox`** gets no list of its own, or it would get a new one every run. It is reported and its to-dos go to Inbox.
- **`rebuild-state` shares phases 2 and 3**, for open projects only and with current titles, as it has no registry to trust. It still reports, and does not pick, when a project's reminders are split across lists. Closed projects' lists are reported and left alone. A project renamed since the last sync gets a new list after a rebuild (README will say so).
- **Closed projects:** one `deleteList` per list. If an open project uses the list, or another closed project is already deleting it, use the new `forgetList`, which drops the registry entry and state file only.
- **`forgetList` timing:** after reminder actions, beside confirmed deletions. Never on a dry run, over the bulk limit, or on an implausible project read.

### Sync behaviour
- **Inbox rerouting:** a to-do sent to the Inbox list for lack of a project list also keeps its state in `inbox.json`.
- **Old state entries:** when an open to-do's entry is in a file other than its own, the run moves it, even if the reminder itself is skipped. The new file is written first, then the old copy is removed. If a crash leaves both, the to-do's own file wins. Finished to-dos are removed from every file.
- **Flags:** `--allow-bulk` and `--allow-list-deletion` replace `--yes`, with no alias. An old plist then fails safely, though only the log shows it.
- **Over 10 closures without `--allow-bulk` (you chose this):** hold back all completions and deletions, skip list deletions and `forgetList`, do everything else, exit 1. Held reminders stay in state, so a later run can close them.
- **Finished projects with 11+ open reminders need both flags.** The messages and README say so.
- **Agent gets neither flag.**

### Lock and timeouts
- **Timeouts:** scans 30s; the permission prompt 120s, because its limit will now really apply.
- **Lock:** non-blocking `flock` on `sync.lock` in the state folder, never deleted, released with `defer` after the whole run. Taken after the legacy-state check and before Things is read. Dry runs skip it.
- **Lock errors:** "already locked" exits 1 and suggests checking for a stuck process; other failures are reported as real errors. Different `THINGSYNC_STATE_DIR` values don't exclude each other (documented).

### Assumptions and scope
- **Unverified:** nil means failure (Apple's header says only "potentially nil"); the process exits while a call is hung. Both have checks below.
- **Repeating projects:** their to-dos might reach Inbox permanently. 17 agent runs on 26 Dec finished without the crash this would cause today, so it doesn't block. If the check finds any, they go to plan 2.
- **Out of scope:** all other review findings (plan 2), including the corrupt-state loop in `rebuild-state`.

## Before cycle 1 (yours, on the real Mac)
- Keep the agent off, including after login: `launchctl disable gui/$(id -u)/org.infernus.thingsync.sync`.
- Run a small throwaway script (I'll supply it) that fetches from an empty list and from one with no completed reminders. If either returns nil, cycle 12 is redesigned first.
- Count open to-dos inside repeating projects in the Things database (I'll supply the query).

**Results (26 Dec 2026, run by the user):**
- Fetches from an empty list, and for completed reminders in a list with none, returned empty arrays, not nil. Cycle 12 stands. What a nil means is still unverified.
- Open to-dos inside repeating projects: 0. Nothing to add to plan 2.

## Cycles (one commit each, suite green at every commit)
Planner cycles touch `ProjectsPlanner.swift` and `ProjectsPlannerTests.swift`. Runner cycles touch `SyncRunner.swift` and `SyncRunnerIntegrationTests.swift`.
1. **Saved ID wins** (planner). Test: a project keeps its own list when another list holds its to-do, including the "Personal" drag. Fix the outdated comments here and in `Registry.swift`.
2. **Contents need a matching title** (planner). Tests (red): a wrong-titled list is not taken; a right-titled list registered to another project, open or closed, is not taken; a hand-made reminder blocks a match on the last registered title. Guards: the last registered title is accepted; a mixed or hand-made list with the current title is accepted.
3. **Title alone respects other owners** (planner). Test: a new "Errands" listed first can't take the existing "Errands" list after its ID changes.
4. **Repair shared lists** (planner). Tests: the first project keeps the list; the other adopts its original by title, or creates one.
5. **Inbox is never a project's list** (planner). Tests: a registry entry pointing at Inbox is ignored; a project titled `Things — Inbox` creates no list and counts as open.
6. **`rebuild-state` uses the same rule.** Tests: Inbox with one filed to-do; personal list with a dragged reminder; empty list titled like a closed project. Correct the "split" and "unattributed" messages, which will no longer be accurate; existing tests check only the list titles in them. Files: `RebuildStateRunner.swift` and its tests, `ProjectsPlanner.swift`.
7. **Persistent fake, guard (not red).** New in-memory Reminders fake for both protocols, leaving existing fakes alone. Test: move, then sync twice; lists and reminders stay stable. New test files only.
8. **Plan `forgetList`** (planner, plus a no-op case in `SyncRunner.swift` so it compiles). Tests: list used by an open project; two closed projects sharing one; Inbox. Guard: an implausible read plans neither action.
9. **Run `forgetList` last** (runner). Tests, using the cycle 7 fake with deletion authorised: after the closed project's reminders are closed, its registry entry and state file are gone and Beta's list remains (red). Guard: a dry run changes nothing.
10. **Rerouted to-dos keep Inbox state** (runner). Tests: unknown project, and closed but registered project; a second run creates nothing. The first one traps, so run it alone to see it fail.
11. **Move old state entries** (runner). Tests: a to-do adopted under a new project, and an otherwise unchanged (skipped) one, both end up only in the new file; with copies in two files, its own wins; a finished to-do leaves every file.
12. **Nil fetch throws.** Test an extracted helper: nil throws, an empty array passes. The call inside `fetch` has no automated test. Files: `EventKitRemindersStore.swift` and its tests.
13. **Working timeout.** Test: a call that ignores cancellation for 2s times out in under 1s. Guards: success, errors, late reply. Files: new `Timeout.swift` and tests in the adapters targets, `EventKitRemindersStore.swift`.
14. **Lock primitive.** Tests: second lock refused, works after release, state folder created. Files: new `RunLock.swift` and tests in Core.
15. **`sync` takes the lock** (runner). Tests: a locked sync never reads Things; a dry run ignores the lock.
16. **`rebuild-state` takes the lock.** Test: a locked rebuild writes nothing.
17. **`--allow-list-deletion`** gates list deletion. Test: bulk permission alone doesn't delete lists. Files: runner, `Thingsync.swift`.
18. **`--allow-bulk` replaces `--yes`.** Test (red): the refusal names `--allow-bulk`. Guard: list permission alone doesn't lift the bulk limit. Files: runner, `SyncRunnerTests.swift`, `Thingsync.swift`, `Planner.swift` comment, README, `plan.md`, and the plist in the same commit.
19. **Hold back only closures** (runner). Test: over the limit, creates and moves happen, closures, list deletions and `forgetList` don't, exit is 1, and a later authorised run finishes the job.
20. **Docs, no test.** List-identity order; outdated launchd sections in README, `plan.md` and `scheduled-task-work.md`; new `docs/manual-checks.md`.

## Manual checks after the work (yours)
- **Registry:** in `~/.local/state/thingsync/_projects.json`, look for projects sharing a `calendar_id`, or pointing at a list that was yours. For a stolen list: rename it back in Reminders first, remove that project's entry, then run `sync --dry-run`.
- **Flags:** on a dry run and a real run, confirm each flag lifts only its own gate, as the CLI has no test target.
- **Hung call:** confirm the process exits after a timeout and a new run can take the lock.
- **Rollout:** reinstall the binary and plist together, run `sync --dry-run`, then sync by hand, then `launchctl enable` and load the agent. Confirm one clean agent run.

## Tests touched by user-visible text
- `SyncRunnerTests.swift:156-166`: the refusal names `--yes`, and the parameter is renamed (cycle 18).
- `SyncRunnerIntegrationTests.swift:288` and `:302`: the list deletion refusal and `assumeYes` (cycle 17).
- Cycle 9's new tests also use `assumeYes`, so cycle 17 updates them.
- These change because the flag itself changes. No other existing test should need editing.

## Deviations
Commits are named by subject, because signing them changes their hashes.
- **`--project "Things — Inbox"` is refused** ("Never treat the Inbox list as a project's list", cycle 5). The plan gave such a project no list but didn't say what naming it should do; without this the run would have covered every Inbox to-do, or crashed if the project had none.
- **Two files touched beyond the cycle's list:** cycle 14 ("Add a lock that lets only one run in at a time") also edits `SyncRunner.swift` to report lock errors; cycle 6 ("Match lists in rebuild-state by the same rule as sync") also edits it to share one helper.
- **Extra tests after the audit** ("Cover the title-match and split-project guards"). The audit found three correct conditions from cycles 3 and 6 that no test would have caught being removed.
- **Existing tests renamed as well as edited** ("Give list deletion its own flag", "Replace --yes with --allow-bulk", cycles 17 and 18). Their names mentioned `--yes`.
