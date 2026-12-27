# Plan 5: Hold back to-dos until their start date

## Problem
- **Upcoming to-dos sync as if they were due now (from code).** The Things query has no date or schedule filter (`ThingsDatabase.swift:132-141`). A start date is only copied onto the reminder (`Mapping.swift:87`). "Cancel Economist", starting 1 August 2027, therefore shows in `Things — Inbox` today.
- **Simply filtering them out would be wrong.** The planner treats a missing to-do as finished and completes its reminder (`Planner.swift:161-174`).

## Decisions
- **Hold back a to-do while its start date is after today (you chose this).** It syncs on the day itself. This covers every list, project lists included.
- **Someday keeps syncing (you chose this).** Only the start date is checked, so a to-do without one is never held. Unverified assumption: Someday to-dos have no future start date. The manual check covers it.
- **A reminder already made for a held to-do is deleted, even with `--on-done complete`.** Completing it would record unfinished work as done. Any alarm, flag or priority you added to it is lost, and it returns as a new reminder.
- **These deletions count towards the 10-reminder limit (you chose this).** A misread date then can't clear your lists. The catch: if more than 10 mirrored to-dos become upcoming between runs, all closures and list deletions wait, and the agent exits 1 every run until you sync with `--allow-bulk`. The first sync may need it too. Not taken: exempting them (no protection) or a separate limit (more code, another flag).
- **A project's own start date is ignored.** Its list stays, and its to-dos sync unless they have a future date themselves. Hiding future projects too would mean reading project dates and deciding what happens to their lists, so I'd make that a separate plan.
- **A deadline doesn't override the start date.** One rule is easier to predict. The alternative, syncing early once the deadline arrives, only matters when a deadline falls before the start date.
- **"Today" is the Mac's local date when the run starts.** `SyncRunner` already takes a clock and time zone (`SyncRunner.swift:264-265`). Flying west over midnight could remove a reminder until the next day.
- **The planner decides, not the Things read.** Held to-dos stay in the run, so they are never mistaken for finished ones. `rebuild-state` may record a held to-do's reminder; the next sync deletes it.
- **Two side effects are documented, not coded around (you chose this).**
  - A hand-made reminder linking to a held to-do makes `rebuild-state` refuse until the start date, or until you remove the link (`RebuildStateRunner.swift:37-41`). Ignoring held to-dos there could duplicate an old unstamped reminder on the start date.
  - A project whose to-dos are all held has an empty list, so if its saved ID is lost, only the title can match it. A renamed project would get a new list.
- **No new output wording.** The line is `  delete  Cancel Economist`. Held to-dos with no reminder are not listed or counted.

## Cycles (one commit each, suite green at every commit)
1. **A calendar day from a clock.** Red: 2026-12-31 23:26 UTC is 31 December in UTC and 1 January one hour ahead. Add the initialiser, always Gregorian like `timestamp`. Files: `YearMonthDay.swift`, new `YearMonthDayTests.swift`.
2. **Days compare in order.** Red: ordering holds across days, months and years. Add `Comparable`. Files: as cycle 1.
3. **Don't create a reminder early.** Red, in the planner: a to-do starting tomorrow with no reminder plans nothing.
   - Held to-dos stay in `openUUIDs`. Don't filter them out at the top of `plan`, or their reminders would be completed.
   - Guards: starting today, yesterday or with no date still creates. A mirrored to-do given a future date never plans `complete`, with `onDone: .complete`; assert only that, so it still holds after cycle 4.
   - `plan` gains a required `today`, passed from the runner's clock. In `CoreTestDefaults.swift`, the existing helper passes a fixed day on. A new helper takes `contents` and must not declare `today`, or it would have the real `plan`'s signature and could call itself. No passing test changes (`PlannerTests.swift:206` calls `plan` with `contents`).
   - The `sync` helper in `RepeatedSyncTests.swift` gains trailing `now` and `timeZone` parameters with defaults.
   - Guard, through the runner: a to-do starting 1 January 2027 is held at 23:26 UTC on 31 December, and created with the time zone an hour ahead.
   - Files: `Planner.swift`, `SyncRunner.swift`, `CoreTestDefaults.swift`, `PlannerTests.swift`, `RepeatedSyncTests.swift`.
4. **Delete a reminder that is already there.** Red: a mirrored to-do given a future date plans `delete` with `onDone: .complete`, found by saved ID or by link alone. Its reminder is in a different list from the to-do's own; expect `delete`, not `move`, carrying the to-do's own list.
   - The held check comes before the move branch. The action carries `targetCalendar`, which the `--project` filter uses (`SyncRunner.swift:368-373`), and the payload, so its line and any failure show the title, not the ID.
   - Files: `Planner.swift`, `PlannerTests.swift`.
5. **Forget a held to-do whose reminder is gone.** Red: a saved entry with no reminder plans `forget`. Files: as cycle 4.
6. **Guards over repeated syncs.** File: `RepeatedSyncTests.swift`.
   - Sync, reschedule to the future, sync twice, then move the clock to the start date: the reminder goes, nothing changes on the repeat, then one open reminder returns.
   - 11 rescheduled to-dos are left alone and the run exits 1; `allowBulk` deletes them.
   - A to-do synced in Alpha, then moved to Beta with a future date: `--project Alpha` changes nothing, and `--project Beta` deletes its reminder.
   - After `rebuild-state`, the next sync deletes a held to-do's reminder.
7. **Docs.**
   - README: the contract, `--allow-bulk`, `--on-done`, the limit section and the agent section (including the big-reschedule case), and `rebuild-state` with a hand-made link or an empty list.
   - README limitations: a repeating to-do's next instance waits for its start date; a future project's undated to-dos still sync; flying west over midnight can remove a reminder for a day.
   - `plan.md`: the Scope and Bulk limit rows. `Planner.swift`: the comments on `plan`. `docs/manual-checks.md`: the check below.

## Manual check to add
- **Steps:** stop the agent, install, and run `thingsync sync --dry-run`. Compare every `delete` line with Upcoming in Things, then sync (with `--allow-bulk` if refused), sync again, and restart the agent.
- **Expected:** "Cancel Economist" is deleted, along with only other to-dos that have a future start date. Someday to-dos stay. The second sync has nothing to do.

## Tests touched by user-visible text
None. `ReportingTests.swift:33-58` and `SyncRunnerIntegrationTests.swift:673` pin line formats that don't change.

## Deviations
- "Read the calendar day from a clock" also changes `Timestamp.swift`: it and the new initialiser share `gregorianCalendar(in:)`, rather than each building the calendar.
