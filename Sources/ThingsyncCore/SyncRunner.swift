import Foundation

public typealias PersistState = (String?, State) throws -> Void

public struct SyncOptions: Sendable {
    public var project: String?
    public var dryRun: Bool
    public var onDone: OnDone
    public var allowBulk: Bool
    /// Permission to delete closed projects' lists, however few there are.
    public var allowListDeletion: Bool

    public init(
        project: String? = nil, dryRun: Bool = false, onDone: OnDone = .complete, allowBulk: Bool = false, allowListDeletion: Bool = false
    ) {
        self.project = project
        self.dryRun = dryRun
        self.onDone = onDone
        self.allowBulk = allowBulk
        self.allowListDeletion = allowListDeletion
    }
}

public enum ProjectSelection {
    case found(ThingsProject)
    case error(String)
}

/// The one project named `name`, or an error message.
public func selectProject(_ projects: [ThingsProject], named name: String) -> ProjectSelection {
    let matches = projects.filter { $0.title == name && $0.status == "incomplete" }
    if matches.isEmpty {
        return .error("no open project named \(pythonRepr(name))")
    }
    if matches.count > 1 {
        return .error("\(pythonRepr(name)) matches \(matches.count) projects; --project cannot disambiguate duplicate titles")
    }
    guard canHaveOwnList(matches[0]) else {
        return .error("\(pythonRepr(name)) has no list of its own; its to-dos go to the Inbox list")
    }
    return .found(matches[0])
}

func calendarInfos(existingCalendars: [CalendarRef], scans: [CalendarScan], todoByUUID: [String: ThingsTodo]) -> [CalendarInfo] {
    zip(existingCalendars, scans).map { _, scan in
        let attested = Set(
            scan.marked.keys.compactMap { uuid -> String? in
                guard let todo = todoByUUID[uuid] else { return nil }
                return todo.projectUUID
            }
        )
        return CalendarInfo(calendarID: scan.calendarID, title: scan.title, attestedProjectUUIDs: attested, hasForeignReminder: scan.hasForeignReminder)
    }
}

/// Maps a thrown error onto the same "State error: …" / "Lock error: …" /
/// "Reminders error: …" stderr line and exit code `main()` uses, regardless of which command
/// (sync or rebuild-state) raised it -- both funnel through the identical
/// top-level catch in Python.
public func errorReport(for error: Error) -> (message: String, code: Int32)? {
    if let error = error as? LegacyStateError {
        return ("State error: \(error)", 1)
    }
    if let error = error as? StateError {
        return ("State error: \(error)", 1)
    }
    if let error = error as? RegistryError {
        return ("State error: \(error)", 1)
    }
    if let error = error as? RunLockError {
        return ("Lock error: \(error)", 1)
    }
    if let error = error as? RemindersError {
        return ("Reminders error: \(error)", 1)
    }
    if let error = error as? ThingsError {
        return ("Things error: \(error); run `thingsync doctor`", 1)
    }
    return nil
}

private let destructiveThreshold = 10
private let printedFailureLimit = 5

/// Refuse to clear reminders wholesale unless explicitly authorised. Only
/// the closures are held back; the rest of the run goes ahead.
///
/// A planner bug or a half-read database should not be able to silently
/// empty someone's reminders. List deletion has its own, separate gate: it
/// always needs `--allow-list-deletion`, however few lists are involved.
public func refusalForBulkDestruction(_ actions: [SyncAction], allowBulk: Bool) -> String? {
    if allowBulk { return nil }

    let destructive = destructiveActions(actions)
    guard destructive.count > destructiveThreshold else { return nil }

    return
        "\(destructive.count) reminders would be completed or deleted, which is more than the \(destructiveThreshold) allowed without confirmation. Re-run with --dry-run to inspect the plan, or --allow-bulk to go ahead."
}

/// Carry out the reminder-level plan, recording each success before moving
/// on.
///
/// Every project's (and the fallback's) state is persisted after every
/// action rather than once at the end: a crash partway through must not
/// leave created or moved reminders unrecorded.
///
/// A reminder write that fails goes to `onFailure` and leaves that to-do's
/// entries alone, so the next run retries it. A failed state save always
/// throws: carrying on could create duplicates.
public func executeSyncActions(
    _ actions: [SyncAction],
    sink: ReminderSinking,
    states: inout [String?: State],
    stateKeyForUUID: [String: String?],
    persist: PersistState,
    onFailure: (SyncAction, Error) throws -> Void = { _, error in throw error }
) throws -> [ActionKind: Int] {
    var tally: [ActionKind: Int] = [:]

    for action in actions {
        let key = stateKeyForUUID[action.uuid]!
        let ownStateBefore = states[key]

        let reminderID: String?
        do {
            reminderID = try write(action, to: sink)
        } catch {
            try onFailure(action, error)
            continue
        }

        switch action.kind {
        case .create, .move, .adopt, .update:
            states[key]?.items[action.uuid] = StateEntry(reminderID: reminderID!, hash: action.payload!.contentHash())
        case .complete, .delete, .forget:
            states[key]?.items.removeValue(forKey: action.uuid)
        case .skip:
            if ownStateBefore?.items[action.uuid] == nil {
                let misplaced = entry(for: action, in: states)
                states[key]?.items[action.uuid] = misplaced
            }
        }

        tally[action.kind, default: 0] += 1
        // The to-do's own file first: a crash between the two writes leaves
        // a second copy, which the next run clears, never a lost entry.
        if states[key] != ownStateBefore {
            try persist(key, states[key]!)
        }
        try removeEntries(for: action.uuid, exceptIn: key, states: &states, persist: persist)
    }

    return tally
}

/// Make `action`'s change in Reminders, if it has one, and return the ID of
/// the reminder it leaves behind.
private func write(_ action: SyncAction, to sink: ReminderSinking) throws -> String? {
    switch action.kind {
    case .create:
        return try sink.create(calendarID: action.calendarID!, payload: action.payload!)
    case .move:
        try sink.move(identifier: action.reminderID!, calendarID: action.calendarID!, payload: action.payload!)
    case .adopt, .update:
        try sink.update(identifier: action.reminderID!, payload: action.payload!)
    case .complete:
        try sink.complete(identifier: action.reminderID!)
    case .delete:
        try sink.delete(identifier: action.reminderID!)
    case .forget, .skip:
        break
    }
    return action.reminderID
}

private func describeFailure(_ action: SyncAction, _ error: Error) -> String {
    let name = action.payload.map { pythonRepr($0.title) } ?? action.uuid
    return "Failed to \(action.kind.rawValue) \(name): \(error)"
}

/// The record of the reminder `action` refers to, whichever file it is in.
private func entry(for action: SyncAction, in states: [String?: State]) -> StateEntry? {
    states.values.compactMap { $0.items[action.uuid] }.first { $0.reminderID == action.reminderID }
}

/// Clear a to-do from every state file but its own, where it was left when
/// its project changed.
private func removeEntries(for uuid: String, exceptIn key: String?, states: inout [String?: State], persist: PersistState) throws {
    for (otherKey, var otherState) in states where otherKey != key {
        if otherState.items.removeValue(forKey: uuid) != nil {
            states[otherKey] = otherState
            try persist(otherKey, otherState)
        }
    }
}

/// Every known entry by to-do. A to-do recorded in several files uses the
/// one its own file holds.
private func mergedItems(_ states: [String?: State], stateKeyForUUID: [String: String?]) -> [String: StateEntry] {
    var items: [String: StateEntry] = [:]
    for (key, state) in states {
        for (uuid, entry) in state.items where items[uuid] == nil || stateKeyForUUID[uuid] == .some(key) {
            items[uuid] = entry
        }
    }
    return items
}

/// What one run read from Things.
private struct ThingsRead {
    let todos: [ThingsTodo]
    let projects: [ThingsProject]
    let todoByUUID: [String: ThingsTodo]
    let projectByUUID: [String: ThingsProject]

    init(loadTodos: () throws -> [ThingsTodo], loadProjects: () throws -> [ThingsProject]) throws {
        todos = try loadTodos()
        projects = try loadProjects()
        todoByUUID = Dictionary(uniqueKeysWithValues: todos.map { ($0.uuid, $0) })
        projectByUUID = Dictionary(uniqueKeysWithValues: projects.map { ($0.uuid, $0) })
    }
}

/// Every state file a run may touch, and which one records each to-do.
private struct LoadedStates {
    var states: [String?: State] = [:]
    var stateKeyForUUID: [String: String?] = [:]

    init(things: ThingsRead, registry: Registry) throws {
        let openProjectUUIDs = Set(things.projects.filter { $0.status == "incomplete" }.map(\.uuid))
        let projectUUIDsToLoad = openProjectUUIDs.union(registry.projects.keys).sorted()

        for uuid in projectUUIDsToLoad {
            let entry = registry.projects[uuid]
            let project = things.projectByUUID[uuid]
            let title = project.map(listTitle(for:)) ?? entry?.title ?? uuid
            let state = try load(from: projectStatePath(uuid), targetList: title, projectUUID: uuid)
            states[uuid] = state
            for todoUUID in state.items.keys {
                stateKeyForUUID[todoUUID] = uuid
            }
        }

        let inboxState = try load(from: inboxStatePath(), targetList: fallbackListTitle, projectUUID: nil)
        states[nil] = inboxState
        for todoUUID in inboxState.items.keys {
            // `stateKeyForUUID[todoUUID] = nil` would remove the key rather
            // than record "this uuid's project is nil" -- the same
            // double-optional dictionary trap `ProjectKey` exists to avoid
            // elsewhere. `updateValue` is the form that actually stores nil.
            stateKeyForUUID.updateValue(nil, forKey: todoUUID)
        }
    }
}

/// Orchestrates one `sync` run: legacy-state guard, project selection,
/// list planning/execution, reminder planning/execution, and the tally
/// summary -- matching cli.py's sync_command phase order exactly.
public final class SyncRunner {
    private let sink: ReminderSinking
    private let calendarManager: CalendarManaging
    private let output: Output
    private let now: () -> Date
    private let timeZone: TimeZone

    public init(
        sink: ReminderSinking, calendarManager: CalendarManaging, output: Output,
        now: @escaping () -> Date = { Date() }, timeZone: TimeZone = .current
    ) {
        self.sink = sink
        self.calendarManager = calendarManager
        self.output = output
        self.now = now
        self.timeZone = timeZone
    }

    public func run(
        _ options: SyncOptions,
        loadTodos: () throws -> [ThingsTodo],
        loadProjects: () throws -> [ThingsProject]
    ) async throws -> Int32 {
        // Phase 1: the legacy-state guard runs before anything else, so no
        // per-project code can ever run against state it would silently
        // duplicate -- and before Things or Reminders is even opened.
        try checkForLegacyState()

        // Taken before Things is read, so this run cannot act on a picture
        // another run has since changed. A dry run writes nothing.
        let lock = options.dryRun ? nil : try RunLock()
        defer { lock?.release() }

        let things = try ThingsRead(loadTodos: loadTodos, loadProjects: loadProjects)
        let (todos, projects) = (things.todos, things.projects)

        var selectedProject: ThingsProject?
        if let projectName = options.project {
            switch selectProject(projects, named: projectName) {
            case .error(let message):
                output.err("Refusing: \(message)")
                return 1
            case .found(let project):
                selectedProject = project
            }
        }

        try await sink.requestAccess()

        // Phase 2: list planning and execution.
        let existingCalendars = calendarManager.allCalendars()
        let scans = try await calendarManager.scan(calendarIDs: existingCalendars.map(\.id))
        let calendarInfoList = calendarInfos(existingCalendars: existingCalendars, scans: scans, todoByUUID: things.todoByUUID)

        let regPath = registryPath()
        var registry = try load(from: regPath)

        // Loaded before any list changes, so a corrupt file leaves the lists
        // as they were.
        let loaded = try LoadedStates(things: things, registry: registry)
        var states = loaded.states
        var stateKeyForUUID = loaded.stateKeyForUUID

        let listActions = planLists(projects: projects, registry: registry, calendars: calendarInfoList)

        let changes = try changeLists(
            listActions, options: options, selected: selectedProject, existing: existingCalendars, registry: &registry)
        var calendarForProject = changes.calendarForProject
        let executedListActions = changes.executed

        // A to-do's project may have no list this run: it closed with the
        // to-do still open, it has the Inbox list's title, or it appeared
        // between the two Things reads (each its own transaction). Such a
        // to-do goes to the Inbox list, and its state goes with it.
        var projectsUsingInbox: Set<String> = []
        for projectUUID in Set(todos.compactMap(\.projectUUID)) where calendarForProject[.project(projectUUID)] == nil {
            calendarForProject[.project(projectUUID)] = calendarForProject[.inbox]
            projectsUsingInbox.insert(projectUUID)
        }

        // Phase 3: reminder planning.
        for todo in todos {
            let ownKey = todo.projectUUID.flatMap { projectsUsingInbox.contains($0) ? nil : $0 }
            stateKeyForUUID.updateValue(ownKey, forKey: todo.uuid)
        }

        let items = mergedItems(states, stateKeyForUUID: stateKeyForUUID)

        var markers: [String: ReminderLocation] = [:]
        for scan in scans {
            for (uuid, reminderID) in scan.marked {
                markers[uuid] = ReminderLocation(calendarID: scan.calendarID, reminderID: reminderID)
            }
        }

        let allReminderIDs = Array(Set(states.values.flatMap { $0.items.values.map(\.reminderID) }))
        let live = sink.resolveLive(allReminderIDs)

        var reminderActions = plan(
            todos: todos, items: items, markers: markers, live: live, contents: sink.contents(Array(live.keys)), calendarForProject: calendarForProject, onDone: options.onDone
        )

        // Leftovers are in no state file; file them with the Inbox's.
        for action in reminderActions where stateKeyForUUID.index(forKey: action.uuid) == nil {
            stateKeyForUUID.updateValue(nil, forKey: action.uuid)
        }

        if let selectedProject {
            let targetCalendarID = calendarForProject[.project(selectedProject.uuid)]!
            reminderActions = reminderActions.filter { action in
                if let calendarID = action.calendarID {
                    return calendarID == targetCalendarID
                }
                return stateKeyForUUID[action.uuid].flatMap { $0 } == selectedProject.uuid
            }
        }

        // Phase 4: output, the bulk-destruction gate, execution, confirmed
        // list deletions, tally summary.
        let interesting = reminderActions.filter { $0.kind != .skip }
        let bulkRefusal = refusalForBulkDestruction(reminderActions, allowBulk: options.allowBulk)
        for action in interesting {
            // A real run only counts what it holds back, or a scheduled one
            // would list it all again every time.
            let isHeldBack = bulkRefusal != nil && destructiveActionKinds.contains(action.kind)
            if options.dryRun || !isHeldBack {
                output.out(describe(action))
            }
        }
        let skipped = reminderActions.count - interesting.count

        let deletions = executedListActions.filter { $0.kind == .deleteList }
        let confirmedDeletions = options.allowListDeletion ? deletions : []
        if !options.allowListDeletion {
            let alsoBulk = bulkRefusal == nil ? "" : ", and this run needs --allow-bulk too"
            for action in deletions {
                output.out("  refused  \(pythonRepr(action.title)): list deletion always needs --allow-list-deletion\(alsoBulk)")
            }
        }

        if options.dryRun {
            output.out("")
            output.out("\(time())  \(interesting.count) actions, \(skipped) unchanged. Nothing written (--dry-run).")
            return 0
        }

        return try execute(
            reminderActions, states: &states, stateKeyForUUID: stateKeyForUUID, registry: &registry,
            deletions: confirmedDeletions, forgettings: executedListActions.filter { $0.kind == .forgetList },
            bulkRefusal: bulkRefusal, skipped: skipped)
    }

    /// Create, rename and adopt the lists the plan calls for, and make sure
    /// there is an Inbox list. Deletions wait until the reminders have moved.
    /// Returns each project's list, and the actions that apply to this run.
    private func changeLists(
        _ listActions: [ListAction], options: SyncOptions, selected: ThingsProject?, existing: [CalendarRef], registry: inout Registry
    ) throws -> (calendarForProject: [ProjectKey: String], executed: [ListAction]) {
        var calendarByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        var calendarForProject: [ProjectKey: String] = [:]
        var executedListActions: [ListAction] = []

        for action in listActions {
            let executeThisOne = selected == nil || action.projectUUID == selected?.uuid
            let key = ProjectKey.project(action.projectUUID)

            switch action.kind {
            case .createList:
                if !executeThisOne {
                    // Guarantees no reminder-planning step ever targets an
                    // unselected project's (possibly not-yet-existing) list.
                    calendarForProject[key] = "__pending__:\(action.projectUUID)"
                } else if options.dryRun {
                    calendarForProject[key] = "(new list) \(action.title)"
                } else {
                    let calendar = try calendarManager.create(title: action.title)
                    calendarByID[calendar.id] = calendar
                    calendarForProject[key] = calendar.id
                    registry.projects[action.projectUUID] = RegistryEntry(calendarID: calendar.id, title: action.title)
                    try save(registry, to: registryPath())
                }
            case .renameList:
                calendarForProject[key] = action.calendarID!
                if executeThisOne, !options.dryRun {
                    try calendarManager.rename(calendarID: action.calendarID!, to: action.title)
                    registry.projects[action.projectUUID] = RegistryEntry(calendarID: action.calendarID, title: action.title)
                    try save(registry, to: registryPath())
                }
            case .adoptList:
                calendarForProject[key] = action.calendarID!
                if executeThisOne, !options.dryRun {
                    if calendarByID[action.calendarID!]?.title != action.title {
                        try calendarManager.rename(calendarID: action.calendarID!, to: action.title)
                    }
                    registry.projects[action.projectUUID] = RegistryEntry(calendarID: action.calendarID, title: action.title)
                    try save(registry, to: registryPath())
                }
            case .keep:
                if action.reason == nil {
                    calendarForProject[key] = action.calendarID!
                }
            case .deleteList, .forgetList:
                break
            }

            if executeThisOne {
                executedListActions.append(action)
                // A list left as it is matters only when previewing, and a refused
                // deletion gets its own line below. A real run reports a
                // deletion or a forgetting once it has happened.
                let isUnchanged = action.kind == .keep && action.reason == nil
                let isRefusedDeletion = action.kind == .deleteList && !options.allowListDeletion
                let isDoneLater = action.kind == .deleteList || action.kind == .forgetList
                if !isRefusedDeletion, options.dryRun || !(isUnchanged || isDoneLater) {
                    output.out(describeListAction(action))
                }
            }
        }

        if let fallbackCalendar = existing.first(where: { $0.title == fallbackListTitle }) {
            calendarForProject[.inbox] = fallbackCalendar.id
        } else if options.dryRun {
            calendarForProject[.inbox] = "(new list) \(fallbackListTitle)"
        } else {
            let fallbackCalendar = try calendarManager.create(title: fallbackListTitle)
            calendarForProject[.inbox] = fallbackCalendar.id
        }

        return (calendarForProject, executedListActions)
    }

    /// Make the reminder changes, then drop the lists no longer wanted, and
    /// report how it went. Returns the exit code.
    private func execute(
        _ actions: [SyncAction], states: inout [String?: State], stateKeyForUUID: [String: String?], registry: inout Registry,
        deletions: [ListAction], forgettings: [ListAction], bulkRefusal: String?, skipped: Int
    ) throws -> Int32 {
        // Over the limit, hold back only what removes something. Creating
        // and moving reminders is safe, and the held ones stay in state, so
        // a later authorised run can still close them.
        let isOverLimit = bulkRefusal != nil
        let permittedActions = isOverLimit ? actions.filter { !destructiveActionKinds.contains($0.kind) } : actions

        // Deferred, so they are printed even if a later state save stops the run.
        var failures: [String] = []
        defer { report(failures) }

        let tally = try executeSyncActions(
            permittedActions, sink: sink, states: &states, stateKeyForUUID: stateKeyForUUID,
            persist: { key, state in
                try save(state, to: key.map { projectStatePath($0) } ?? inboxStatePath())
            },
            onFailure: { action, error in failures.append(describeFailure(action, error)) }
        )

        // A reminder that failed to move out of a list would be deleted with it.
        if !isOverLimit, failures.isEmpty {
            for action in deletions {
                try calendarManager.delete(calendarID: action.calendarID!)
                try stopTracking(projectUUID: action.projectUUID, registry: &registry)
                output.out(describeListAction(action))
            }
            for action in forgettings {
                try stopTracking(projectUUID: action.projectUUID, registry: &registry)
                output.out(describeListAction(action))
            }
        }

        var summaryParts = tally.filter { $0.key != .skip }.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.value) \($0.key.rawValue)" }
        if !failures.isEmpty {
            summaryParts.append("\(failures.count) failed")
        }
        let summary = summaryParts.isEmpty ? "nothing to do" : summaryParts.joined(separator: ", ")
        output.out("")
        output.out("\(time())  \(summary) (\(skipped) unchanged)")

        if let bulkRefusal {
            let rest = failures.isEmpty ? "; everything else was done" : ""
            output.err("Refusing: \(bulkRefusal) Those reminders, and the lists of closed projects, were left alone\(rest).")
            return 1
        }
        return failures.isEmpty ? 0 : 1
    }

    private func time() -> String {
        timestamp(now(), in: timeZone)
    }

    /// A few lines are enough: the same reminders fail again every run.
    private func report(_ failures: [String]) {
        failures.prefix(printedFailureLimit).forEach(output.err)
        if failures.count > printedFailureLimit {
            output.err("and \(failures.count - printedFailureLimit) more")
        }
    }

    private func stopTracking(projectUUID: String, registry: inout Registry) throws {
        try? FileManager.default.removeItem(at: projectStatePath(projectUUID))
        registry.projects.removeValue(forKey: projectUUID)
        try save(registry, to: registryPath())
    }
}
