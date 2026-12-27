import Foundation
import Testing
@testable import ThingsyncCore

private final class RecordedOutput: Output {
    private(set) var lines: [String] = []
    func out(_ line: String) { lines.append(line) }
    func err(_ line: String) { lines.append(line) }
}

private func tempStateDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    setenv(stateDirEnvironmentVariable, dir.path, 1)
    return dir
}

private let alpha = ThingsProject(uuid: "ALPHA", title: "Alpha", status: "incomplete")
private let beta = ThingsProject(uuid: "BETA", title: "Beta", status: "incomplete")

private func closed(_ project: ThingsProject) -> ThingsProject {
    ThingsProject(uuid: project.uuid, title: project.title, status: "completed")
}

private func todo(_ uuid: String, in project: String?) -> ThingsTodo {
    ThingsTodo(uuid: uuid, title: "to-do \(uuid)", projectUUID: project)
}

@discardableResult
private func sync(
    _ store: InMemoryReminders, _ options: SyncOptions = SyncOptions(), todos: [ThingsTodo], projects: [ThingsProject],
    now: @escaping () -> Date = { Date() }, timeZone: TimeZone = .current
) async throws -> Int32 {
    try await SyncRunner(sink: store, calendarManager: store, output: RecordedOutput(), now: now, timeZone: timeZone)
        .run(options, loadTodos: { todos }, loadProjects: { projects })
}

/// Alpha is registered to Beta's list, as the old matching rule could leave
/// it, and still tracks one reminder there.
private func storeWhereAlphaSharesBetasList(root: URL) throws -> InMemoryReminders {
    let store = InMemoryReminders(lists: [CalendarRef(id: "SHARED", title: "Beta"), CalendarRef(id: "INBOX", title: fallbackListTitle)])
    let reminder = store.addReminder(titled: "to-do U1", to: "SHARED", mirroring: "U1")
    try save(
        Registry(projects: [
            "ALPHA": RegistryEntry(calendarID: "SHARED", title: "Alpha"), "BETA": RegistryEntry(calendarID: "SHARED", title: "Beta"),
        ]), to: registryPath(root: root))
    try save(
        State(targetList: "Alpha", items: ["U1": StateEntry(reminderID: reminder, hash: "")], projectUUID: "ALPHA"),
        to: projectStatePath("ALPHA", root: root))
    return store
}

// An extension of the one serialized suite, because these tests change
// THINGSYNC_STATE_DIR (see SyncRunnerIntegrationTests.swift).
extension StateDirectoryEnvironmentTests {
    @Test func movingATodoThenSyncingAgainChangesNothingElse() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        try await sync(store, todos: [todo("U1", in: "ALPHA")], projects: [alpha, beta])
        let listsBefore = store.lists

        let moved = [todo("U1", in: "BETA")]
        try await sync(store, todos: moved, projects: [alpha, beta])
        let remindersAfterMove = store.reminders
        try await sync(store, todos: moved, projects: [alpha, beta])

        #expect(store.lists == listsBefore)
        #expect(store.openReminders(inListTitled: "Beta") == ["to-do U1"])
        #expect(store.reminders == remindersAfterMove)
        #expect(store.createdReminders == 1)
    }

    @Test func aClosedProjectSharingAListIsForgottenAfterItsRemindersAreClosed() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try storeWhereAlphaSharesBetasList(root: dir)

        let code = try await sync(store, SyncOptions(allowListDeletion: true), todos: [], projects: [closed(alpha), beta])

        #expect(code == 0)
        #expect(store.openReminders(inListTitled: "Beta") == [])
        #expect(try load(from: registryPath(root: dir)).projects.keys.sorted() == ["BETA"])
        #expect(!FileManager.default.fileExists(atPath: projectStatePath("ALPHA", root: dir).path))
        #expect(store.listID(titled: "Beta") == "SHARED")
    }

    @Test func aDryRunForgetsNothing() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try storeWhereAlphaSharesBetasList(root: dir)

        try await sync(store, SyncOptions(dryRun: true, allowListDeletion: true), todos: [], projects: [closed(alpha), beta])

        #expect(store.openReminders(inListTitled: "Beta") == ["to-do U1"])
        #expect(try load(from: registryPath(root: dir)).projects.keys.sorted() == ["ALPHA", "BETA"])
        #expect(FileManager.default.fileExists(atPath: projectStatePath("ALPHA", root: dir).path))
    }

    @Test func aTodoInAnUnknownProjectIsTrackedInTheInbox() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        let todos = [todo("U1", in: "NEVER-SEEN")]

        try await sync(store, todos: todos, projects: [alpha])
        try await sync(store, todos: todos, projects: [alpha])

        #expect(store.openReminders(inListTitled: fallbackListTitle) == ["to-do U1"])
        #expect(store.createdReminders == 1)
        #expect(try load(from: inboxStatePath(root: dir), targetList: fallbackListTitle).items.keys.sorted() == ["U1"])
    }

    @Test func anOpenTodoInAClosedProjectIsTrackedInTheInbox() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        let todos = [todo("U1", in: "ALPHA")]
        try await sync(store, todos: todos, projects: [alpha])

        try await sync(store, todos: todos, projects: [closed(alpha)])
        try await sync(store, todos: todos, projects: [closed(alpha)])

        #expect(store.openReminders(inListTitled: fallbackListTitle) == ["to-do U1"])
        #expect(store.createdReminders == 1)
        #expect(try load(from: inboxStatePath(root: dir), targetList: fallbackListTitle).items.keys.sorted() == ["U1"])
    }

    private func trackedTodos(_ project: String?, root: URL) throws -> [String] {
        let path = project.map { projectStatePath($0, root: root) } ?? inboxStatePath(root: root)
        return try load(from: path, targetList: fallbackListTitle, projectUUID: project).items.keys.sorted()
    }

    /// Sync a to-do in Alpha, then file its state somewhere else too or instead.
    private func syncedStoreWithTodosInAlpha(_ todos: [ThingsTodo], root: URL) async throws -> (InMemoryReminders, State) {
        let store = InMemoryReminders()
        try await sync(store, todos: todos, projects: [alpha, beta])
        return (store, try load(from: projectStatePath("ALPHA", root: root), targetList: "Alpha", projectUUID: "ALPHA"))
    }

    @Test func anUnchangedTodosStateMovesToItsOwnFile() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let todos = [todo("U1", in: "ALPHA")]
        let (store, state) = try await syncedStoreWithTodosInAlpha(todos, root: dir)
        try FileManager.default.removeItem(at: projectStatePath("ALPHA", root: dir))
        try save(State(targetList: "Beta", items: state.items, projectUUID: "BETA"), to: projectStatePath("BETA", root: dir))

        try await sync(store, todos: todos, projects: [alpha, beta])

        #expect(try trackedTodos("ALPHA", root: dir) == ["U1"])
        #expect(try trackedTodos("BETA", root: dir) == [])
    }

    @Test func anAdoptedTodosStateMovesToItsOwnFile() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let todos = [todo("U1", in: "ALPHA")]
        let (store, _) = try await syncedStoreWithTodosInAlpha(todos, root: dir)
        try FileManager.default.removeItem(at: projectStatePath("ALPHA", root: dir))
        let stale = ["U1": StateEntry(reminderID: "GONE", hash: "")]
        try save(State(targetList: "Beta", items: stale, projectUUID: "BETA"), to: projectStatePath("BETA", root: dir))

        try await sync(store, todos: todos, projects: [alpha, beta])

        #expect(try trackedTodos("ALPHA", root: dir) == ["U1"])
        #expect(try trackedTodos("BETA", root: dir) == [])
        #expect(store.createdReminders == 1)
    }

    @Test func aTodosOwnFileWinsOverACopyInAnother() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        // Many to-dos, so picking a file by luck cannot pass.
        let todos = (1...20).map { todo("U\($0)", in: $0.isMultiple(of: 2) ? "ALPHA" : "BETA") }
        let store = InMemoryReminders()
        try await sync(store, todos: todos, projects: [alpha, beta])
        let written = store.reminders
        for project in ["ALPHA", "BETA"] {
            let path = projectStatePath(project, root: dir)
            var state = try load(from: path, targetList: project, projectUUID: project)
            for other in todos where other.projectUUID != project {
                let decoy = store.addReminder(titled: "decoy", to: store.lists[0].id)
                state.items[other.uuid] = StateEntry(reminderID: decoy, hash: "")
            }
            try save(state, to: path)
        }

        try await sync(store, todos: todos, projects: [alpha, beta])

        #expect(store.reminders.filter { $0.value.title != "decoy" } == written)
        #expect(try trackedTodos("ALPHA", root: dir).count == 10)
        #expect(try trackedTodos("BETA", root: dir).count == 10)
    }

    @Test func aFinishedTodoLeavesEveryStateFile() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let (store, state) = try await syncedStoreWithTodosInAlpha([todo("U1", in: "ALPHA")], root: dir)
        try save(State(targetList: "Beta", items: state.items, projectUUID: "BETA"), to: projectStatePath("BETA", root: dir))

        try await sync(store, todos: [], projects: [alpha, beta])

        #expect(try trackedTodos("ALPHA", root: dir) == [])
        #expect(try trackedTodos("BETA", root: dir) == [])
    }

    @Test func overTheBulkLimitEverythingButClosuresGoesAheadAndALaterRunFinishes() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let gamma = ThingsProject(uuid: "GAMMA", title: "Gamma", status: "incomplete")
        let finishing = (1...11).map { todo("DONE\($0)", in: "ALPHA") }
        let store = InMemoryReminders()
        try await sync(store, todos: finishing + [todo("MOVES", in: "BETA")], projects: [alpha, beta, gamma])
        // Gamma has ended up registered to Beta's list, so it is due to be forgotten.
        var registry = try load(from: registryPath(root: dir))
        registry.projects["GAMMA"] = registry.projects["BETA"]
        try save(registry, to: registryPath(root: dir))
        let todos = [todo("MOVES", in: nil), todo("NEW", in: "BETA")]
        let projects = [closed(alpha), beta, closed(gamma)]

        let code = try await sync(store, SyncOptions(allowListDeletion: true), todos: todos, projects: projects)

        #expect(code == 1)
        #expect(store.openReminders(inListTitled: "Beta") == ["to-do NEW"])
        #expect(store.openReminders(inListTitled: fallbackListTitle) == ["to-do MOVES"])
        #expect(store.openReminders(inListTitled: "Alpha").count == 11)
        #expect(try load(from: registryPath(root: dir)).projects.keys.sorted() == ["ALPHA", "BETA", "GAMMA"])

        let retry = try await sync(store, SyncOptions(allowBulk: true, allowListDeletion: true), todos: todos, projects: projects)

        #expect(retry == 0)
        #expect(store.listID(titled: "Alpha") == nil)
        #expect(try load(from: registryPath(root: dir)).projects.keys.sorted() == ["BETA"])
    }
}

private let migrating = [todo("U1", in: "ALPHA"), todo("U2", in: "BETA")]

/// Two to-dos synced, then put back as the version before stamping left them.
private func storeFromBeforeStamping(root: URL) async throws -> InMemoryReminders {
    let store = InMemoryReminders()
    try await sync(store, todos: migrating, projects: [alpha, beta])
    store.removeStamps()
    for project in ["ALPHA", "BETA"] {
        let path = projectStatePath(project, root: root)
        var state = try load(from: path, targetList: project, projectUUID: project)
        state.items = state.items.mapValues { StateEntry(reminderID: $0.reminderID, hash: "before-stamping") }
        try save(state, to: path)
    }
    return store
}

private func links(_ store: InMemoryReminders) -> [String] {
    store.reminders.values.compactMap(\.url).sorted()
}

extension StateDirectoryEnvironmentTests {
    @Test func oneSyncStampsEveryLinkAndCreatesNothing() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeFromBeforeStamping(root: dir)

        try await sync(store, todos: migrating, projects: [alpha, beta])

        #expect(links(store) == [markerURL("U1"), markerURL("U2")])
        #expect(store.createdReminders == 2)
        let changes = store.changedReminders

        try await sync(store, todos: migrating, projects: [alpha, beta])

        #expect(store.changedReminders == changes)
    }

    @Test func aStampingSyncThatFailsPartwayIsFinishedByTheNext() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeFromBeforeStamping(root: dir)
        store.failingWrites = [try #require(store.reminders.first { $0.value.todoUUID == "U1" }).key]

        let code = try await sync(store, todos: migrating, projects: [alpha, beta])
        store.failingWrites = []
        try await sync(store, todos: migrating, projects: [alpha, beta])

        #expect(code == 1)
        #expect(links(store) == [markerURL("U1"), markerURL("U2")])
        #expect(store.createdReminders == 2)
    }

    @Test func stampingOneProjectFirstLeavesTheRestForLater() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeFromBeforeStamping(root: dir)

        try await sync(store, SyncOptions(project: "Alpha"), todos: migrating, projects: [alpha, beta])
        try await sync(store, todos: migrating, projects: [alpha, beta])

        #expect(links(store) == [markerURL("U1"), markerURL("U2")])
        #expect(store.createdReminders == 2)
    }

    @Test func aHandMadeReminderWithALinkIsLeftAloneAndItsTodoGetsItsOwn() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [CalendarRef(id: "MINE", title: "Personal")])
        let mine = store.addReminder(titled: "my note", to: "MINE", mirroring: "U1")
        store.removeStamps()
        let before = store.reminders[mine]

        try await sync(store, todos: [todo("U1", in: "ALPHA")], projects: [alpha])

        #expect(store.reminders[mine] == before)
        #expect(store.openReminders(inListTitled: "Alpha") == ["to-do U1"])
    }
}

extension StateDirectoryEnvironmentTests {
    @Test func editsMadeInRemindersArePutBack() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let todos = [ThingsTodo(uuid: "U1", title: "Buy milk", projectUUID: "ALPHA", deadline: "2026-08-25")]
        let store = InMemoryReminders()
        try await sync(store, todos: todos, projects: [alpha])
        let written = store.reminders
        let id = try #require(written.keys.first)
        store.edit(id) {
            $0.title = "renamed"
            $0.isCompleted = true
            $0.dueDate = ReminderDate(day: YearMonthDay(year: 2026, month: 8, day: 25)!, hour: 9, minute: 30)
            $0.repeats = true
        }

        try await sync(store, todos: todos, projects: [alpha])

        #expect(store.reminders == written)
        let changes = store.changedReminders

        try await sync(store, todos: todos, projects: [alpha])

        #expect(store.changedReminders == changes)
    }
}

/// Synced, then the state is lost.
private func storeWithoutState(_ todos: [ThingsTodo], root: URL) async throws -> InMemoryReminders {
    let store = InMemoryReminders()
    try await sync(store, todos: todos, projects: [alpha, beta])
    for path in [projectStatePath("ALPHA", root: root), projectStatePath("BETA", root: root), inboxStatePath(root: root)] {
        try? FileManager.default.removeItem(at: path)
    }
    return store
}

extension StateDirectoryEnvironmentTests {
    @Test(arguments: [OnDone.complete, .delete]) func aFinishedTodoIsClosedEvenIfItsStateWasLost(onDone: OnDone) async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeWithoutState([todo("U1", in: "ALPHA")], root: dir)

        let code = try await sync(store, SyncOptions(onDone: onDone), todos: [], projects: [alpha, beta])

        #expect(code == 0)
        #expect(store.openReminders(inListTitled: "Alpha") == [])
        #expect(store.reminders.count == (onDone == .delete ? 0 : 1))
    }

    @Test func leftoversCountTowardsTheBulkLimit() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeWithoutState((1...11).map { todo("U\($0)", in: "ALPHA") }, root: dir)

        let code = try await sync(store, todos: [], projects: [alpha, beta])

        #expect(code == 1)
        #expect(store.openReminders(inListTitled: "Alpha").count == 11)
    }

    @Test func restrictingToAProjectLeavesOtherListsLeftovers() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = try await storeWithoutState([todo("U1", in: "ALPHA"), todo("U2", in: "BETA")], root: dir)

        try await sync(store, SyncOptions(project: "Alpha"), todos: [], projects: [alpha, beta])

        #expect(store.openReminders(inListTitled: "Alpha") == [])
        #expect(store.openReminders(inListTitled: "Beta") == ["to-do U2"])
    }
}

extension StateDirectoryEnvironmentTests {
    @Test(arguments: [(0, [String]()), (3600, ["to-do U1"])]) func aTodoIsCreatedOnceItsStartDateArrivesInTheMacsTimeZone(
        secondsAhead: Int, expected: [String]
    ) async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let lateOn31December = Date(timeIntervalSince1970: 1_798_759_560)  // 2026-12-31 23:26 UTC
        let store = InMemoryReminders()
        let todos = [ThingsTodo(uuid: "U1", title: "to-do U1", startDate: "2027-01-01")]

        try await sync(
            store, todos: todos, projects: [], now: { lateOn31December },
            timeZone: try #require(TimeZone(secondsFromGMT: secondsAhead)))

        #expect(store.openReminders(inListTitled: fallbackListTitle) == expected)
    }
}

private func todo(_ uuid: String, in project: String? = nil, starting startDate: String) -> ThingsTodo {
    ThingsTodo(uuid: uuid, title: "to-do \(uuid)", projectUUID: project, startDate: startDate)
}

/// A clock reading midday UTC on `day`.
private func midday(_ day: String) -> @Sendable () -> Date {
    let date = ISO8601DateFormatter().date(from: "\(day)T12:00:00Z")!
    return { date }
}

private let beforeTheStart = midday("2026-12-27")
private let onTheStart = midday("2027-01-05")

extension StateDirectoryEnvironmentTests {
    private func syncOn(
        _ now: @escaping () -> Date, _ store: InMemoryReminders, _ options: SyncOptions = SyncOptions(), todos: [ThingsTodo],
        projects: [ThingsProject] = [alpha, beta]
    ) async throws -> Int32 {
        try await sync(store, options, todos: todos, projects: projects, now: now, timeZone: try #require(TimeZone(secondsFromGMT: 0)))
    }

    @Test func aRescheduledTodoLosesItsReminderUntilItsStartDate() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        _ = try await syncOn(beforeTheStart, store, todos: [todo("U1", in: "ALPHA")])
        let rescheduled = [todo("U1", in: "ALPHA", starting: "2027-01-05")]

        _ = try await syncOn(beforeTheStart, store, todos: rescheduled)

        #expect(store.reminders.isEmpty)
        let changes = store.changedReminders

        _ = try await syncOn(beforeTheStart, store, todos: rescheduled)

        #expect(store.reminders.isEmpty)
        #expect(store.changedReminders == changes)
        #expect(store.createdReminders == 1)

        _ = try await syncOn(onTheStart, store, todos: rescheduled)
        _ = try await syncOn(onTheStart, store, todos: rescheduled)

        #expect(store.openReminders(inListTitled: "Alpha") == ["to-do U1"])
        #expect(store.reminders.count == 1)
        #expect(store.createdReminders == 2)
    }

    @Test func rescheduledTodosCountTowardsTheBulkLimit() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        _ = try await syncOn(beforeTheStart, store, todos: (1...11).map { todo("U\($0)", in: "ALPHA") })
        let rescheduled = (1...11).map { todo("U\($0)", in: "ALPHA", starting: "2027-01-05") }

        let code = try await syncOn(beforeTheStart, store, todos: rescheduled)

        #expect(code == 1)
        #expect(store.openReminders(inListTitled: "Alpha").count == 11)

        let retry = try await syncOn(beforeTheStart, store, SyncOptions(allowBulk: true), todos: rescheduled)

        #expect(retry == 0)
        #expect(store.reminders.isEmpty)
    }

    @Test func aTodoMovedAndRescheduledBelongsToItsNewProject() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        _ = try await syncOn(beforeTheStart, store, todos: [todo("U1", in: "ALPHA")])
        let synced = store.reminders
        let moved = [todo("U1", in: "BETA", starting: "2027-01-05")]

        _ = try await syncOn(beforeTheStart, store, SyncOptions(project: "Alpha"), todos: moved)

        #expect(store.reminders == synced)

        _ = try await syncOn(beforeTheStart, store, SyncOptions(project: "Beta"), todos: moved)

        #expect(store.reminders.isEmpty)
    }

    @Test func theSyncAfterRebuildStateDeletesAHeldTodosReminder() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        _ = try await syncOn(beforeTheStart, store, todos: [todo("U1", in: "ALPHA")])
        let rescheduled = [todo("U1", in: "ALPHA", starting: "2027-01-05")]

        let code = try await RebuildStateRunner(sink: store, calendarManager: store, output: RecordedOutput())
            .run(loadTodos: { rescheduled }, loadProjects: { [alpha, beta] })

        #expect(code == 0)
        #expect(try trackedTodos("ALPHA", root: dir) == ["U1"])

        _ = try await syncOn(beforeTheStart, store, todos: rescheduled)

        #expect(store.reminders.isEmpty)
    }
}
