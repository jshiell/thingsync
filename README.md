# thingsync

A one-way mirror from **Things 3** into **Apple Reminders**, so your to-dos are
reachable from Siri, Apple Watch, CarPlay and shared lists.

Things is the source of truth. Reminders is a reflection of it.

## The contract: Reminders is disposable output

This is worth understanding before you run it.

- Every open Things **project** gets its own Reminders list, named to match —
  created automatically, renamed automatically if you rename the project in
  Things. To-dos with no project (Inbox, or sitting directly in an area) land
  in one fixed fallback list, `Things — Inbox`.
- **A to-do with a start date after today is held back** until that day, in
  every list, even if its deadline comes first. A to-do with no start date is
  never held. A reminder already made for a held to-do is deleted, even without
  `--on-done delete`, since the work isn't finished. Alarms, flags and priority
  you added to it are lost, and it returns as a new reminder. These deletions
  count towards the 10-reminder limit.
- **Edits you make in Reminders are never copied to Things, and are put back on
  the next run.** Rename, tick off or re-date a mirrored reminder and the next
  sync restores it; drag one into a different list and it is moved back. The
  title, notes, link, due and start dates and completion are restored, and a
  repeat you add is removed. Alarms, flags and priority are never touched. The
  run's `update` line names what differed.
- A project's list is safe to delete entirely. A later sync rebuilds it.
- When a project is completed, cancelled or deleted in Things, its Reminders
  list is deleted too — but only once thingsync can prove every reminder in it
  is its own (see "Deleting a project's list" below).
- Reminders you created by hand in any thingsync-owned list are **never**
  touched, even if they link to a to-do in Things. thingsync only ever modifies
  reminders — and lists — it can prove are its own. A copy of a mirrored
  reminder that keeps its stamped link counts as thingsync's, so it is closed
  once the to-do is finished.
- A to-do you finish in Things has its reminder completed (or deleted, with
  `--on-done delete`) even if thingsync's state was lost. These count towards
  the 10-reminder limit.
- **Run thingsync on one Mac only, and don't share its lists with someone else
  who runs it.** Each copy would close the other's reminders, because its own
  Things has no such to-dos.

## Install

Requires macOS 14+ and Things 3 (launched at least once, so its database exists).

```sh
make install   # builds, code-signs, and installs to ~/.local/bin/thingsync
```

`make` on its own lists the other targets.

Needs a self-signed code-signing identity named `thingsync local signer` in
your keychain (Keychain Access → Certificate Assistant → Create a Certificate
→ type "Code Signing" → "Let me override defaults" so it's marked trusted for
code signing — created once, see `scheduled-task-work.md`). Signing with a
stable identity means a later rebuild doesn't force a fresh Reminders prompt.
It does *not* give thingsync its own TCC identity separate from the terminal
you run it from — see Permissions below.

## Permissions

thingsync needs two grants, and **both attach to your terminal, not to
thingsync**. macOS assigns privacy grants to the *responsible process*, which is
the app that launched the script.

> **This is a real privilege expansion, not a footnote.** Granting Full Disk
> Access to Ghostty/iTerm2/Terminal grants it to *everything you ever run from
> that terminal*, not just this tool. Decide whether you are comfortable with
> that before proceeding. Using a separate terminal app solely for thingsync is
> a reasonable way to contain it.

1. **Full Disk Access** — `~/Library/Group Containers/` is TCC protected, so the
   Things database is unreadable without it.
   System Settings → Privacy & Security → Full Disk Access → add your terminal.
   **Then restart the terminal**: macOS binds the decision when a process starts,
   so a running terminal keeps its old answer.

2. **Reminders access** — granted by prompt the first time you run `sync`.

Check both at any time:

```sh
thingsync doctor
```

`doctor` reports each grant, names the responsible host process alongside it, and
proves the database is readable by actually opening it. It exits non-zero if
anything is wrong. Run from a terminal, it checks the terminal's access, not the
launch agent's: for the agent, read its log. The host process matters because the failure states are
ambiguous without it — `notDetermined` means either "nothing has asked yet" *or*
"this host cannot ask"; `denied` means either "you said no" *or* "the grant is on
a different app".

## Usage

Always do the first run dry:

```sh
thingsync sync --dry-run   # print the plan for every project, write nothing
thingsync sync             # do it — creates one list per open project
```

| Flag | Effect |
|---|---|
| `--project NAME` | Restrict this run to one project's list, by title. A to-do that has since moved out of that project is left alone rather than implicitly widening scope. An ambiguous name (two projects with the same title) is a hard error, not a silent first match. So is `Things — Inbox`, since a project with that title has no list of its own. |
| `--dry-run` | Print the plan and write nothing at all — not even a new list. |
| `--on-done delete` | Delete finished reminders instead of completing them. Reminders of held to-dos are deleted either way. |
| `--allow-bulk` | Authorise completing/deleting more than 10 reminders in one run, including those of held to-dos. |
| `--allow-list-deletion` | Authorise deleting the lists of projects that are no longer open. Always needed, even for one list. |

A finished project with more than 10 open reminders needs both of the last two.
They replace the old `--yes`, which no longer exists: an old launch agent plist
that still passes it will fail, and only the log will show it.

Other commands:

```sh
thingsync doctor          # check permissions
thingsync rebuild-state   # reconstruct the registry and every state file from Reminders
```

## How identity survives

Apple documents `calendarItemIdentifier` as *local*: "A full sync with the
calendar will lose this identifier." iCloud Reminders full-syncs are routine.

If that identifier were the key, one resync plus a naive "reminder gone → user
deleted it → recreate" rule would duplicate your entire list, permanently.

So durable identity is written **in band**, on the reminder itself:

```
reminder.URL = things:///show?id=<things-uuid>&via=thingsync
```

`via=thingsync` is the stamp: an open reminder whose link lacks it is treated as
yours, though a completed one with a plain Things link still counts as
thingsync's, since older versions wrote those.

This survives state-file loss by construction — the marker is what `rebuild-state`
scans for — and doubles as a working deep link back into Things — tap it and Things
opens the to-do. State lives under `~/.local/state/thingsync/` (set
`THINGSYNC_STATE_DIR` to move it) and is only ever a fast-path cache:
`projects/<project-uuid>.json` per project, `inbox.json` for the fallback list,
and `_projects.json` — the registry mapping each project UUID to the Reminders
list currently mirroring it. `sync.lock` in the same folder stops two runs
overlapping: a second `sync` or `rebuild-state` exits with an error instead of
waiting. Runs using different `THINGSYNC_STATE_DIR` values don't exclude each
other.

**Whether the marker itself survives an actual iCloud full resync is unverified.**
The design assumes it does — that's the whole reason `calendarItemIdentifier` (which
Apple documents as local and lost on a full sync) isn't the key — but no test here
triggers a real full resync to confirm the `URL` field survives one. What is verified,
by an opt-in live test, is the local path: `setURL_` → save → scan-and-recover. Treat
the resync claim as a design assumption, not a confirmed fact, until it's checked
against a real resync (see `plan.md`'s "Verified facts" table).

Consequences worth knowing:

- **Deleting the state file is safe.** The next run adopts every reminder via its
  marker. No duplicates.
- **Corrupting the state file is a hard error**, never a silent "start fresh" —
  that is the duplication path again. Run `thingsync rebuild-state`. It rewrites
  what it can match and removes the other state files.
- `rebuild-state` writes nothing, and exits 1, while an open to-do's only
  reminders have unstamped links. It names each one: delete the reminder if
  thingsync made it (the next sync recreates it, or for a held to-do the sync on
  its start date), or remove its link if you did.
- A reminder you made yourself that links to a held to-do also makes
  `rebuild-state` refuse, until the start date or until you remove the link.
- Each project gets its own state file, keyed by the project's UUID rather
  than its title, so renaming a project in Things never trips a "wrong list"
  guard the way a title-keyed file would.

## List identity is weaker than reminder identity

`EKReminder` has a `URL` field to carry the marker above. `EKCalendar` — a
Reminders list — has no such field: no notes, no URL, nothing writable that
isn't user-visible. So a project's list can't carry an in-band marker at all,
and has to be found another way. Each step is finished for every open project
before the next begins:

1. **The saved list ID** (in `_projects.json`), for as long as it still
   resolves. A list's contents can't override it: dragging one reminder into
   another list must not hand that list over. If two projects have saved the
   same list, the first in Things' order keeps it.
2. **Contents and title together.** The list holds this project's to-dos *and*
   has the project's current title, or the last one thingsync gave it. Under
   that older title, a hand-made reminder rules the list out.
3. **Title alone**, only when exactly one list matches and it holds no other
   project's to-dos.
4. Otherwise a new list is created. That can leave an old, empty list behind
   for you to delete, which is safer than taking over the wrong one.

Steps 2 and 3 skip any list registered to another project. The
`Things — Inbox` list is never treated as a project's list, so a project with
that exact title gets no list of its own: each run says so, and its to-dos go
to the Inbox list.

`rebuild-state` has no saved IDs to trust, so it uses steps 2 and 3 with
current titles only. A project renamed in Things since the last sync therefore
gets a new list after a rebuild. A project whose to-dos are all held has an
empty list, so if its saved ID is lost only the title can match it. If one
project's reminders are spread over several lists it reports them and records
nothing; the next sync gathers them into one list. Closed projects' lists are
reported and left alone.

### Deleting a project's list

When a project closes (completed, cancelled, or gone from Things entirely),
thingsync will delete its Reminders list — but removing a calendar removes
everything inside it, including completed reminders, so the safety rule above
applies to lists too: deletion only proceeds once a full scan (completed
reminders included, not just the open ones a normal sync scans) shows every
reminder in the list is thingsync's own. Any reminder it can't prove ownership
of refuses the deletion, and that refusal is printed **every run** until you
resolve it by hand — never silenced after the first time you saw it. List
deletion also always requires `--allow-list-deletion`, independent of the usual
completion/deletion threshold: it's a bigger blast radius than completing one
reminder, since it also erases that project's completed-reminder history.

If another project is using the closed project's list, the list stays and
thingsync just stops tracking the closed project.

### Runs over the 10-reminder limit

Without `--allow-bulk`, a run that would complete or delete more than 10
reminders leaves all of those alone, deletes no lists, does everything else and
exits 1. The reminders left alone stay tracked, so a later run with the flag
closes them.

Deleting the reminders of held to-dos counts too. If you give more than 10
mirrored to-dos a future start date between two runs, their reminders stay, as do
any other closures, until you run `sync --allow-bulk`. The first sync after
upgrading may need it.

## Upgrading to stamped links

Older versions wrote links without `&via=thingsync`. The first sync stamps every
reminder thingsync is tracking, so expect one `update` for each. An open reminder
it has lost track of would then count as yours. Before upgrading, stop the launch
agent, sync once with the old version, and run this to list any such reminders:

```sh
swift scripts/find-stranded-reminders.swift
```

Close each reminder it lists, or remove its link if you made it.

Don't delete state files or run `rebuild-state` between installing and the first
full sync.

## Migrating from the single-list version

If you used the flat single-list version of thingsync before, `sync` will
refuse to run and name the manual migration steps the first time you run it
after upgrading: delete the old list by hand, delete its old state file, then
re-run `sync` to build fresh per-project lists. This check exists so the
upgrade itself can't silently duplicate your entire list — the old, now
unwatched state file would otherwise sit there forever while every to-do got
mirrored again into a brand new list.

## Running it in the background

`org.infernus.thingsync.sync.plist` is a launch agent that runs `sync` at login
and every five minutes, logging to `/Users/jsh/Library/Logs/thingsync.log`. The
paths to the binary and the log are specific to one machine, so edit them first.

Each run that gets as far as writing prints a timed summary line, such as
`2026-12-27 10:14  nothing to do (215 unchanged)`. Error lines are timed too.
The log is not rotated; an unchanged run adds about 50 bytes, or roughly 5 MB a
year.

A reminder that can't be written is reported and tried again next run; the rest
of the run goes ahead, deletes no lists and exits 1. Only the first 5 failures
are printed.

The agent passes neither permission flag, so it never deletes a list and never
completes or deletes more than 10 reminders in one run. When it holds something
back, only the log says so; run `sync` by hand with the flags to finish the job.
Over the 10-reminder limit, every run also exits 1 until then. Rescheduling many
to-dos to a later date can cause this.

Install the binary and the plist together, and sync by hand once before loading
the agent:

```sh
make install
thingsync sync --dry-run
thingsync sync
make agent-start   # copies the plist, loads the agent and syncs at once
```

To upgrade, check out the version you want, then:

```sh
make update        # builds, stops the agent, installs and does a dry run
thingsync sync     # once you have read the dry run
make agent-start
```

`make agent-stop` unloads the agent until the next login or `make agent-start`.
`make agent-status` shows its state, and `make log` follows its log. `make update`
doesn't move the agent to a custom `THINGSYNC_INSTALL_DIR`: the plist names
`/Users/jsh/.local/bin/thingsync`.

macOS decides privacy access by the program responsible for the run, which under
launchd is thingsync itself rather than your terminal. Early tests with a
wrapper app found its access to the Things database did not last between runs
(see `scheduled-task-work.md`), but the agent in this repo has since run
repeatedly without being refused. If yours is refused, the log will show it.

## Limitations

- **Checklists** flatten into notes text as `☐ item` lines. EventKit exposes no
  public API for nested reminders — `EKReminder` has no `parentReminder`. (A
  private `parentID` exists; it is deliberately not used.) Completed and
  cancelled checklist items are omitted rather than shown as outstanding.
- **Tags** become `#tag` text in the notes. EventKit has no public tag API.
- **Breadcrumbs** are reconstructed. things.py sets `heading_title` *or*
  `project_title` on a to-do, never both, and never sets `area_title` on a to-do
  owned by a project — so thingsync resolves heading → project → area itself to
  produce `Area › Project › Heading`.
- **Repeating to-dos** mirror as the single next instance, with no recurrence rule.
- **A repeating to-do's next instance** appears on its start date, not before.
- **A project's own start date is ignored.** A future project keeps its list, and
  its to-dos with no start date still sync.
- **"Today" is the Mac's date when the run starts.** Flying west over midnight can
  remove a reminder until the next day.
- **`reminder_time` is not mapped.** A to-do with an explicit reminder time loses
  it. No alarms are ever set — one alarm per mirrored to-do would be an avalanche.
- **Reminders-side edits are lost** on the next run, by design.
- **Un-completing** a to-do in Things creates a fresh reminder; the previously
  completed one is left in place.
- A run sees Things as it was at one moment. An edit made while it is reading is
  picked up by the next run.
- Things must have been launched at least once on this Mac.
- **List identity recovery is weaker than reminder identity recovery** (see
  above): if a list's saved ID stops resolving and its title doesn't match
  either, thingsync creates a second list and moves the reminders there.
- **A user with 100+ open Things projects gets 100+ Reminders lists.** Not
  addressed here — flagged as an open product question if it becomes a real
  problem in practice, not solved speculatively.
- **`rebuild-state` only matches a list whose title is an open project's
  current title.** Anything else is reported and left for you to resolve by
  hand.

## Development

```sh
make verify                            # the verify gate; see AGENTS.md
make verify SWIFT_FLAGS=--disable-sandbox   # under nono or another nested sandbox
make deps                              # update Swift package dependencies
make test-live                         # touches real data; stop the agent first

swift build -c release && swift test   # the same gate without make
swift test --disable-sandbox           # under nono or another nested sandbox

THINGSYNC_LIVE=1 swift test --filter ThingsyncAdaptersTests   # opt-in, touches the real Things DB and Reminders
```

`Planner.swift`, `ProjectsPlanner.swift`, `Mapping.swift`, `State.swift` and
`Registry.swift` (all in `Sources/ThingsyncCore`) are pure and carry the test
weight. `Sources/ThingsyncAdapters` holds the only two things that touch the
OS: `ThingsDatabase.swift` (a direct SQLite reader, reverse-engineered from
`things.py`'s own schema and queries — see `plan.md`'s M5 section) and
`EventKitRemindersStore.swift`, which splits into `EventKitCalendarManager`
(enumerate/create/rename/delete lists, and scan their contents) and
`EventKitRemindersStore` (create/update/move/complete/delete one reminder,
given an already-resolved calendar).

Writes commit one at a time (`commit: true`) rather than batching. Batching is
faster on a first run but makes a batch all-or-nothing, which contradicts the
rule that state is persisted incrementally as each write succeeds.

thingsync was originally written in Python and ported to Swift for
distribution (no `mise`/`uv`/venv setup) and to remove the main practical
obstacle to a future resident-process background agent (see `plan.md` for
the full rationale, and why that's not the same as solving it). The port was
a strict one-to-one translation with no behaviour changes; `plan.md` has the
full milestone-by-milestone record, including the empirically-verified
platform facts it depends on.
