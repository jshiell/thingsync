# Manual checks

Checks only a person can do, on the real Mac. Mark one verified only with evidence.

## Plan 1: safe list ownership (`docs/plans/1-safe-list-ownership.md`)

Keep the launch agent off until the last check.

### 1. Registry has no shared or stolen lists — verified 2026-12-27
- **Evidence:** the user checked the registry and found no two projects sharing a `calendar_id`, and confirmed every list they made by hand is still there under its own name. The dry run below was not needed for this.
- **Steps:** open `~/.local/state/thingsync/_projects.json`. Look for two projects with the same `calendar_id`, and for a project whose `calendar_id` is a list you made yourself.
- **If a project has taken one of your lists:** rename the list back in Reminders first, remove that project's entry from the file, then run `thingsync sync --dry-run`.
- **Expected:** each project has its own list. In the dry run, a removed project shows `create_list` or `adopt_list`, never your own list.

### 2. Each flag lifts only its own gate — open
The command line itself has no automated tests.
- **Steps:** with a finished project whose list still exists, run `thingsync sync --dry-run`, then again with `--allow-bulk`, then with `--allow-list-deletion`. Repeat without `--dry-run`. Run `thingsync sync --yes` too.
- **Expected:** `--allow-bulk` alone still refuses to delete the list. `--allow-list-deletion` alone deletes it only if no more than 10 reminders are being closed. `--yes` is rejected as an unknown option.

### 3. The process exits after a hung call — open
Unverified: that a run ends promptly while a Reminders call is still stuck.
- **Steps:** run `thingsync sync` from a terminal app that has Full Disk Access but has never been asked for Reminders access (without Full Disk Access it fails on the Things database before the prompt), and leave the permission prompt unanswered for two minutes.
- **Expected:** it reports `timed out waiting for the Reminders permission prompt`, returns to the shell, and a second `thingsync sync` is not told another run holds the lock.

### 4. Rollout — open
- **Steps:** follow README § "Running it in the background": install the binary and plist together, dry run, sync by hand, then enable and load the agent. Wait five minutes.
- **Expected:** `/tmp/thingsync.log` ends with a clean run, and `launchctl print gui/$(id -u)/org.infernus.thingsync.sync` shows `last exit code = 0`.
