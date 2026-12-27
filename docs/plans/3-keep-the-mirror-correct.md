# Plan 3: Keep the mirror correct

## Problem
- **Edits in Reminders stick (from code).** Sync compares Things with its saved hash and never looks at the reminder itself (`Planner.swift`, the `skip` branch). The README promises the opposite.
- **Finished to-dos can stay open in Reminders (from code).** Closures come only from saved state, so if state is lost first, nothing closes them.
- **Hand-made reminders can be taken over (from code).** Any reminder with a `things:///show?id=` link counts as thingsync's (the scan in `EventKitRemindersStore.swift`), so it can be moved, overwritten, or deleted with its list.
- **`rebuild-state` leaves corrupt files behind (reproduced).** It only rewrites files for lists it matches.
- **Leftover tag links crash sync (reproduced).** The tag join returns the to-do twice, and `SyncRunner` traps on the duplicate.
- **Cancelled checklist items show as outstanding (reproduced).** `ThingsSource.swift` drops only `completed`.
- **A non-Gregorian Mac crashes sync (reproduced in a spike).** EventKit raises an exception for such dates (`dateComponents` in `EventKitRemindersStore.swift`).

## Decisions
### Putting edits back
- **Edits are put back, ticks included (you chose this).** Compared: title, notes, link, due and start dates, repeat rule, and completion. Alarms, flags and priority are never touched.
- **A repeat added in Reminders is removed (you chose this)**, in the same save as the other fields. Apple lists an error for a repeating reminder with no due date, so restoring the date alone could fail every run. Completing a reminder removes its repeat too, or the next occurrence might open with the same stamp and be closed every run.
- **A time of day counts as an edit, except 00:00**, which means "no time": some start dates read back that way without anyone setting it.
- **Not differences:** an empty versus a missing title or notes, `\r\n` versus `\n`, and different encodings of the same accent. Dates are converted to Gregorian when read.
- **The `update` line names the field that differs**, so a reminder rewritten on every run shows up in the log.

### Ownership
- **Links are stamped (you chose this):** `things:///show?id=<uuid>&via=thingsync`. Only stamped links count as thingsync's. This changes every hash, so the first run updates every reminder once.
- **Completed reminders with an unstamped link still count as thingsync's.** They were finished before stamping and will never be rewritten; otherwise no older project's list could ever be deleted. Cost: a completed hand-made reminder with a Things link doesn't protect its list, as now.
- **`rebuild-state` refuses, writes nothing and exits 1** while any open to-do has an open reminder with a plain link and none with a stamped one. Otherwise, running it before the first new sync would duplicate every reminder. A corrupt state file makes sync recommend `rebuild-state`, so the refusal must give a way out: it names each to-do and its list, and says to delete the reminder if thingsync made it (it will be recreated), or remove its link if you did.
- **Leftovers are completed (you chose this):** a stamped, open reminder whose to-do isn't open, and isn't in saved state, is closed as `--on-done` says and counts towards the 10-reminder limit. With `--project`, only those in that project's list.
- **One Mac only, and no one else's thingsync in a shared list.** Another copy would close reminders for to-dos its own Things can't see. The README will say so.

### Rebuild and tests
- **`rebuild-state` deletes every `projects/*.json`, and `inbox.json`, that it didn't just write**, after saving the registry. Nothing else is deleted.
- **No defaults in Core**, so the real EventKit code can't silently omit the new port method, the scan's new plain-links field or the new `plan()` argument. The test target supplies them instead, so existing tests stay unedited: an empty default for the method, a shorter `CalendarScan` initialiser, and a `plan()` overload that builds contents matching each to-do, since empty ones would turn an expected skip into an update.
- **A reminder that resolves but has no contents is updated**, not skipped.

## Before cycle 1 (yours): done
**Results (27 Dec 2026, run by the user):**
- Things opens a link with an extra `via` part, so the stamp stands.
- All 215 reminders read back exactly as written, comparing title, notes, link and dates.
- 9 of 218 (6 of 215 in the first check) have a start time of 00:00, with no time zone and no alarm. No due date has a time. What adds it is unverified.

## Cycles (one commit each, suite green at every commit)
1. **Mirror only incomplete checklist items.** Test: an item with status `canceled`, as the database spells it, isn't mirrored. Keep only `incomplete`. Files: `ThingsSource.swift` and its tests.
2. **One row per to-do.** Test: a to-do with one real tag and one leftover link is returned once, with the real tag. Replace the tag and checklist joins with `CASE WHEN EXISTS(…) THEN 1 END`, since the code tests for NULL. Files: `ThingsDatabase.swift` and its tests.
3. **Always Gregorian dates (guard, not red).** The test can't fail on a Gregorian Mac; the spike is the evidence. Files: `EventKitRemindersStore.swift` and its tests.
4. **Make the fake realistic (guard).** `InMemoryReminders` stores the whole payload, link and completion, and writes them on update and move. Existing tests stay green. File: `InMemoryReminders.swift`.
5. **`rebuild-state` refuses before migration.** Tests: a to-do with only a plain link is refused, state is untouched, and the message names the to-do, its list and what to do. Guard: a stamped reminder beside a plain one is allowed. The rule is "in the plain set and not in `marked`", across all lists. `marked` still includes plain links until cycle 6, so real rebuilds behave as today until then. Live test: the scan reports a plain link. Files: `Mapping.swift`, `Ports.swift`, `RebuildStateRunner.swift` and its tests, `EventKitRemindersStore.swift`, `InMemoryReminders.swift`, live tests, new `CoreTestDefaults.swift` in the Core tests.
6. **Write and trust stamped links.** Tests on an extracted rule: open and stamped is ours; open and plain is hand-made; completed with either is ours. Migration tests: plain links with state intact are all stamped in one run with none created, and a second run writes nothing; the same after a failure partway; and after a `--project` run first. Also: a hand-made reminder with a link is untouched and its to-do gets its own. Files: `Mapping.swift`, new `ReminderOwnership.swift` in Core, `EventKitRemindersStore.swift`, `InMemoryReminders.swift`, `RepeatedSyncTests.swift`, `MappingTests.swift`, live tests.
7. **Compare a reminder with what it should be.** Tests: each compared field, a time such as 09:30, a repeat and completion are each named as a difference; 00:00 and everything under "Not differences" isn't. Files: new `ReminderContents.swift` in Core and its tests.
8. **Put edits back** (planner and runner together, since the planner alone wouldn't compile or would rewrite everything). Planner tests: edited is updated and names the field; missing contents is updated. Guard: untouched is skipped. Runner test: a renamed, ticked, timed and repeating reminder is restored, and the next run changes nothing. Live tests: the same against EventKit, including a 09:30 due time with an alarm, and a repeat on a to-do with no deadline; and completing a repeating reminder leaves nothing open. Files: `Planner.swift`, `Reporting.swift`, `Ports.swift`, `SyncRunner.swift`, `EventKitRemindersStore.swift`, `InMemoryReminders.swift`, `CoreTestDefaults.swift`, `PlannerTests.swift`, `ReportingTests.swift`, `RepeatedSyncTests.swift`, live tests.
9. **Close leftovers** (planner and runner together, since the planner's new action would trap in today's runner). Tests: finish a to-do, delete state, sync, and it's closed; `--on-done delete` deletes it; more than 10 are held back. Guard: `--project` leaves other lists' leftovers alone. The action carries its list ID and uses the Inbox state key. Correct the rebuild message "orphan … left as-is". Files: `Planner.swift`, `SyncRunner.swift`, `RebuildStateRunner.swift` and tests.
10. **`rebuild-state` clears what it didn't write.** Test: a corrupt file for an open project with no matching list, then a rebuild, then a sync that succeeds. Guard: `sync.lock` and an unknown file in the state folder survive. Files: `RebuildStateRunner.swift` and its tests.
11. **Docs.** README contract, stamped links, one-Mac warning; `plan.md`; `docs/manual-checks.md`.

## Installing it (yours)
Stop the agent first, and leave it off until the last step.
1. **Sync once with the old version**, and make sure it finishes with no errors. This records new to-dos, refreshes saved IDs and proves the state files are readable. Then keep a copy of the old binary, in case you need to rebuild with it.
2. **Look for stranded reminders.** Run a read-only check (I'll supply it) that lists open reminders with a Things link that are in no state file. Close them, or remove the link if you made them; after the upgrade they'd count as hand-made and never be closed.
3. **Run the opt-in live tests.** They create and delete their own temporary lists. The agent must be off, or it could close their reminders midway.
4. **Install, then `sync --dry-run`.** It must show an `update` for every existing reminder and no `create`, except for to-dos added since step 1. Stop if it shows more.
5. **Sync straight away, then again.** The first run must have no failures and the second must change nothing.
6. **Tick and rename a reminder**, sync, and confirm both are put back. Then load the agent.

Don't delete state files or run `rebuild-state` between installing and the first full sync.

## Tests touched by user-visible text
- `MappingTests.swift:5` and `:25` pin the unstamped link (cycle 6).
- `PlannerTests.swift`, `anOrphanedMarkerWithNoStateEntryAndNoOpenTodoProducesNoAction`, pins the old leftover behaviour (cycle 9).
- `RebuildStateRunnerTests.swift:101` checks only for the to-do's ID in the orphan message, so it should pass unchanged.

## Deviations
- Cycle 9 (30dc19f): `RebuildStateRunnerTests` now also checks that the orphan message says the next sync closes them. The plan expected that test to pass unchanged.
- Audit fix (61373cc): the stranded-reminder script counts only the Inbox state file and the files of registered projects, as sync does.
- Audit fix (05e4ad7): a date read from another calendar is converted in that calendar's time zone.
- Audit fix (45b4c70): added a live test that ticks a repeating reminder and reopens it (not yet run), Core tests for another `via` value and a stamped copy in another list, and README lines on copies and stranded reminders.
- Left as is (audit): on a non-Gregorian Mac, a date read back with no calendar attached would be misread and the reminder rewritten every run. Whether EventKit returns such a date is unverified.
- Left as is (audit): tick a reminder, lose its state, sync, then untick the old one, and both copies stay open until the to-do is finished.
- Fix after merge (6b06a5d): the live tests share one EventKit store; EventKit refused one of them for having too many.
