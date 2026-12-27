import Foundation
import Testing
@testable import ThingsyncCore

private final class FakeCalendarManager: CalendarManaging {
    private(set) var calendars: [CalendarRef]
    private var scansByID: [String: CalendarScan]
    private(set) var created: [String] = []
    private(set) var renamed: [(String, String)] = []
    private(set) var deleted: [String] = []
    private var nextID = 0

    init(calendars: [CalendarRef] = [], scans: [CalendarScan] = []) {
        self.calendars = calendars
        scansByID = Dictionary(uniqueKeysWithValues: scans.map { ($0.calendarID, $0) })
    }

    func allCalendars() -> [CalendarRef] { calendars }

    func create(title: String) throws -> CalendarRef {
        nextID += 1
        let calendar = CalendarRef(id: "NEW-\(nextID)", title: title)
        calendars.append(calendar)
        scansByID[calendar.id] = CalendarScan(calendarID: calendar.id, title: title, marked: [:], hasForeignReminder: false)
        created.append(title)
        return calendar
    }

    func rename(calendarID: String, to title: String) throws {
        if let index = calendars.firstIndex(where: { $0.id == calendarID }) {
            calendars[index] = CalendarRef(id: calendarID, title: title)
        }
        renamed.append((calendarID, title))
    }

    func delete(calendarID: String) throws {
        calendars.removeAll { $0.id == calendarID }
        deleted.append(calendarID)
    }

    func scan(calendarIDs: [String]) async throws -> [CalendarScan] {
        calendarIDs.map { id in
            scansByID[id] ?? CalendarScan(calendarID: id, title: calendars.first { $0.id == id }?.title ?? "", marked: [:], hasForeignReminder: false)
        }
    }
}

private final class FakeSyncSink: ReminderSinking {
    var live: [String: String]
    private(set) var calls: [String] = []
    private var nextID = 0
    var requestAccessError: Error?

    init(live: [String: String] = [:]) {
        self.live = live
    }

    func requestAccess() async throws {
        if let requestAccessError { throw requestAccessError }
    }

    func resolveLive(_ identifiers: [String]) -> [String: String] {
        let wanted = Set(identifiers)
        return live.filter { wanted.contains($0.key) }
    }

    func create(calendarID: String, payload: ReminderPayload) throws -> String {
        nextID += 1
        let identifier = "NEW-\(nextID)"
        calls.append("create \(calendarID) \(payload.title)")
        return identifier
    }

    func update(identifier: String, payload: ReminderPayload) throws {
        calls.append("update \(identifier)")
    }

    func move(identifier: String, calendarID: String, payload: ReminderPayload) throws {
        calls.append("move \(identifier) \(calendarID)")
    }

    func complete(identifier: String) throws {
        calls.append("complete \(identifier)")
    }

    func delete(identifier: String) throws {
        calls.append("delete \(identifier)")
    }
}

private final class FakeOutput: Output {
    private(set) var outLines: [String] = []
    private(set) var errLines: [String] = []
    func out(_ line: String) { outLines.append(line) }
    func err(_ line: String) { errLines.append(line) }
}

private func fallbackCalendar() -> CalendarRef {
    CalendarRef(id: "INBOX", title: fallbackListTitle)
}

private func tempStateDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    setenv(stateDirEnvironmentVariable, dir.path, 1)
    return dir
}

// Every test here mutates THINGSYNC_STATE_DIR, a process-global. Added as
// an extension on StateDirectoryEnvironmentTests (declared
// @Suite(.serialized) in StateDirectoryEnvironmentTests.swift) rather than
// a second serialized suite of its own: .serialized only constrains a
// suite's own children against each other, not two independent serialized
// suites against each other, so a second suite here would still race the
// first (confirmed: it did, the first time this was tried).
extension StateDirectoryEnvironmentTests {
    @Test func aBrandNewProjectGetsAListAndItsTodoIsCreated() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(),
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        #expect(manager.created == ["Website"])
        #expect(sink.calls.contains("create NEW-1 Buy tiles"))
    }

    @Test func dryRunWritesNoRemindersAndCreatesNoLists() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(dryRun: true),
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        #expect(manager.created == [])
        #expect(sink.calls == [])
        #expect(!FileManager.default.fileExists(atPath: projectStatePath("P1", root: dir).path))
    }

    @Test func bulkDestructionRefusalStopsBeforeAnySinkWrite() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }

        var gone: [String: StateEntry] = [:]
        for i in 0...10 {
            gone["U\(i)"] = StateEntry(reminderID: "R\(i)", hash: "h")
        }
        try save(State(targetList: "Website", items: gone, projectUUID: "P1"), to: projectStatePath("P1", root: dir))
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))

        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let sink = FakeSyncSink(live: Dictionary(uniqueKeysWithValues: gone.values.map { ($0.reminderID, "CAL-P1") }))
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(code == 1)
        #expect(sink.calls == [])
    }

    @Test func projectScopingSelectsOnlyTheNamedProject() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(project: "Website"),
            loadTodos: {
                [
                    ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1"),
                    ThingsTodo(uuid: "U2", title: "Book flight", projectUUID: "P2"),
                ]
            },
            loadProjects: {
                [
                    ThingsProject(uuid: "P1", title: "Website", status: "incomplete"),
                    ThingsProject(uuid: "P2", title: "Travel", status: "incomplete"),
                ]
            }
        )

        #expect(code == 0)
        #expect(manager.created == ["Website"])
        let titlesCreatedFor = sink.calls.filter { $0.hasPrefix("create") }.map { $0.split(separator: " ").dropFirst(2).joined(separator: " ") }
        #expect(titlesCreatedFor == ["Buy tiles"])
    }

    @Test func anUnknownProjectNameIsAHardError() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: output)

        let code = try await runner.run(
            SyncOptions(project: "Nonexistent"),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 1)
        #expect(output.errLines.contains { $0.contains("Nonexistent") })
        #expect(manager.created == [])
    }

    @Test func anAmbiguousProjectNameIsAHardErrorNotAFirstMatch() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: output)

        let code = try await runner.run(
            SyncOptions(project: "Errands"),
            loadTodos: { [] },
            loadProjects: {
                [
                    ThingsProject(uuid: "P1", title: "Errands", status: "incomplete"),
                    ThingsProject(uuid: "P2", title: "Errands", status: "incomplete"),
                ]
            }
        )

        #expect(code == 1)
        #expect(output.errLines.contains { $0.contains("Errands") && $0.contains("matches") })
        #expect(manager.created == [])
    }

    @Test func namingAClosedProjectIsAHardErrorNotACrash() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink()
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: output)

        let code = try await runner.run(
            SyncOptions(project: "Website"),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(code == 1)
        #expect(output.errLines.contains { $0.contains("no open project named") })
        #expect(manager.created == [])
    }

    @Test func namingAProjectTitledLikeTheInboxIsAHardError() async throws {
        // It has no list of its own, so there is nothing to restrict the run to.
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let sink = FakeSyncSink()
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: FakeCalendarManager(calendars: [fallbackCalendar()]), output: output)

        let code = try await runner.run(
            SyncOptions(project: fallbackListTitle),
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy milk")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: fallbackListTitle, status: "incomplete")] }
        )

        #expect(code == 1)
        #expect(output.errLines.contains { $0.contains("has no list of its own") })
        #expect(sink.calls == [])
    }

    @Test func aListDeletionIsRefusedAndReportedWithoutItsFlag() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))

        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let sink = FakeSyncSink()
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: output)

        let code = try await runner.run(
            SyncOptions(),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(code == 0)
        #expect(manager.deleted == [])
        #expect(output.outLines.contains { $0.contains("--allow-list-deletion") })
    }

    @Test func aConfirmedListDeletionRemovesTheListAndItsState() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        try save(State(targetList: "Website", items: [:], projectUUID: "P1"), to: projectStatePath("P1", root: dir))

        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let sink = FakeSyncSink()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(allowListDeletion: true),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(code == 0)
        #expect(manager.deleted == ["CAL-P1"])
        #expect(!FileManager.default.fileExists(atPath: projectStatePath("P1", root: dir).path))
        #expect(try load(from: registryPath(root: dir)).projects["P1"] == nil)
    }

    @Test func aCompletedInboxTodoIsClosedWithoutCrashing() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try save(
            State(targetList: fallbackListTitle, items: ["U1": StateEntry(reminderID: "R1", hash: "h")], projectUUID: nil),
            to: inboxStatePath(root: dir)
        )

        let manager = FakeCalendarManager(calendars: [fallbackCalendar()])
        let sink = FakeSyncSink(live: ["R1": "INBOX"])
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            SyncOptions(),
            loadTodos: { [] },
            loadProjects: { [] }
        )

        #expect(code == 0)
        #expect(sink.calls == ["complete R1"])
    }

    @Test func syncHardErrorsOnLegacyStateBeforeTouchingThingsOrReminders() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try "{\"version\": 1, \"target_list\": \"Scratch\", \"items\": {}}".write(
            to: dir.appendingPathComponent("Scratch.json"), atomically: true, encoding: .utf8
        )

        let sink = FakeSyncSink()
        let manager = FakeCalendarManager()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: FakeOutput())

        do {
            _ = try await runner.run(
                SyncOptions(),
                loadTodos: { Issue.record("Things must not be read once legacy state is found"); return [] },
                loadProjects: { Issue.record("Things must not be read once legacy state is found"); return [] }
            )
            Issue.record("expected LegacyStateError")
        } catch let error as LegacyStateError {
            let report = errorReport(for: error)
            #expect(report?.message.contains("Scratch.json") == true)
            #expect(report?.message.lowercased().contains("migrate") == true)
            #expect(report?.code == 1)
        }
        #expect(sink.calls == [])
    }

    @Test func aSyncDuringAnotherRunNeverReadsThings() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let otherRun = try RunLock(root: dir)
        defer { otherRun.release() }
        let runner = SyncRunner(sink: FakeSyncSink(), calendarManager: FakeCalendarManager(), output: FakeOutput())

        await #expect(throws: RunLockError.self) {
            try await runner.run(
                SyncOptions(),
                loadTodos: { Issue.record("Things must not be read while another run holds the lock"); return [] },
                loadProjects: { Issue.record("Things must not be read while another run holds the lock"); return [] }
            )
        }
    }

    @Test func aDryRunIgnoresTheLock() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let otherRun = try RunLock(root: dir)
        defer { otherRun.release() }
        let runner = SyncRunner(sink: FakeSyncSink(), calendarManager: FakeCalendarManager(), output: FakeOutput())

        let code = try await runner.run(SyncOptions(dryRun: true), loadTodos: { [] }, loadProjects: { [] })

        #expect(code == 0)
    }

    @Test func theLockIsReleasedWhenASyncFails() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let sink = FakeSyncSink()
        sink.requestAccessError = RemindersError("denied")
        let runner = SyncRunner(sink: sink, calendarManager: FakeCalendarManager(), output: FakeOutput())

        await #expect(throws: RemindersError.self) {
            try await runner.run(SyncOptions(), loadTodos: { [] }, loadProjects: { [] })
        }

        try RunLock(root: dir).release()
    }

    @Test func bulkPermissionAloneDoesNotDeleteLists() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let runner = SyncRunner(sink: FakeSyncSink(), calendarManager: manager, output: FakeOutput())

        _ = try await runner.run(
            SyncOptions(allowBulk: true),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(manager.deleted == [])
    }

    @Test func listPermissionAloneDoesNotLiftTheBulkLimit() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let items = Dictionary(uniqueKeysWithValues: (0...10).map { ("U\($0)", StateEntry(reminderID: "R\($0)", hash: "h")) })
        try save(State(targetList: "Website", items: items, projectUUID: "P1"), to: projectStatePath("P1", root: dir))
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let sink = FakeSyncSink(live: Dictionary(uniqueKeysWithValues: items.values.map { ($0.reminderID, "CAL-P1") }))
        let output = FakeOutput()
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: output)

        let code = try await runner.run(
            SyncOptions(allowListDeletion: true),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(code == 1)
        #expect(sink.calls == [])
        #expect(manager.deleted == [])
        #expect(output.errLines.contains { $0.contains("--allow-bulk") })
    }

    @Test func aFinishedProjectOverTheBulkLimitIsToldItNeedsBothFlags() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let items = Dictionary(uniqueKeysWithValues: (0...10).map { ("U\($0)", StateEntry(reminderID: "R\($0)", hash: "h")) })
        try save(State(targetList: "Website", items: items, projectUUID: "P1"), to: projectStatePath("P1", root: dir))
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        let output = FakeOutput()
        let runner = SyncRunner(
            sink: FakeSyncSink(live: Dictionary(uniqueKeysWithValues: items.values.map { ($0.reminderID, "CAL-P1") })),
            calendarManager: FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()]),
            output: output)

        _ = try await runner.run(
            SyncOptions(),
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(output.outLines.contains { $0.contains("--allow-list-deletion") && $0.contains("--allow-bulk") })
    }
}

@Test func mainReportsADeniedRemindersGrantWithoutATraceback() {
    let error = RemindersError("Reminders access was not granted; run `thingsync doctor`")

    let report = errorReport(for: error)

    #expect(report?.code == 1)
    #expect(report?.message.contains("thingsync doctor") == true)
}

private func sync(
    _ store: InMemoryReminders, _ output: FakeOutput, _ options: SyncOptions = SyncOptions(), todos: [ThingsTodo],
    projects: [ThingsProject] = []
) async throws -> Int32 {
    try await SyncRunner(sink: store, calendarManager: store, output: output)
        .run(options, loadTodos: { todos }, loadProjects: { projects })
}

extension StateDirectoryEnvironmentTests {
    @Test func aRunWithAFailedReminderReportsItAndExitsOne() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        store.failingWrites = ["Buy milk"]
        let output = FakeOutput()

        let code = try await sync(store, output, todos: [ThingsTodo(uuid: "U1", title: "Buy milk"), ThingsTodo(uuid: "U2", title: "Buy eggs")])

        #expect(code == 1)
        #expect(store.openReminders(inListTitled: fallbackListTitle) == ["Buy eggs"])
        #expect(output.errLines.contains { $0.contains("Failed to create 'Buy milk'") && $0.contains("could not save") })
        #expect(output.outLines.contains { $0.contains("1 create, 1 failed") })
    }

    @Test func afterAFailureNoListIsDeletedOrForgotten() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [
            CalendarRef(id: "CAL-P1", title: "Done"), CalendarRef(id: "CAL-P3", title: "Open"), fallbackCalendar(),
        ])
        store.failingWrites = ["Buy milk"]
        let registered = [
            "P1": RegistryEntry(calendarID: "CAL-P1", title: "Done"),
            "P2": RegistryEntry(calendarID: "CAL-P3", title: "Shared"),
            "P3": RegistryEntry(calendarID: "CAL-P3", title: "Open"),
        ]
        try save(Registry(projects: registered), to: registryPath(root: dir))

        _ = try await sync(
            store, FakeOutput(), SyncOptions(allowListDeletion: true), todos: [ThingsTodo(uuid: "U1", title: "Buy milk")],
            projects: [
                ThingsProject(uuid: "P1", title: "Done", status: "completed"),
                ThingsProject(uuid: "P2", title: "Shared", status: "completed"),
                ThingsProject(uuid: "P3", title: "Open", status: "incomplete"),
            ])

        #expect(store.listID(titled: "Done") == "CAL-P1")
        #expect(try load(from: registryPath(root: dir)).projects.keys.sorted() == ["P1", "P2", "P3"])
    }

    @Test func aFailureAlongsideHeldBackClosuresDoesNotClaimTheRestWasDone() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [fallbackCalendar()])
        var items: [String: StateEntry] = [:]
        for i in 0...10 {
            items["U\(i)"] = StateEntry(reminderID: store.addReminder(titled: "old \(i)", to: "INBOX", mirroring: "U\(i)"), hash: "h")
        }
        try save(State(targetList: fallbackListTitle, items: items), to: inboxStatePath(root: dir))
        store.failingWrites = ["Buy milk"]
        let output = FakeOutput()

        _ = try await sync(store, output, todos: [ThingsTodo(uuid: "NEW", title: "Buy milk")])

        #expect(output.errLines.contains { $0.contains("Refusing:") })
        #expect(!output.errLines.contains { $0.contains("everything else was done") })
    }

    @Test func earlierFailuresArePrintedWhenAStateSaveStopsTheRun() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        // A file where the project state folder belongs, so that save fails.
        try Data().write(to: dir.appendingPathComponent("projects"))
        let store = InMemoryReminders()
        store.failingWrites = ["Buy milk"]
        let output = FakeOutput()

        await #expect(throws: StateError.self) {
            _ = try await sync(
                store, output, todos: [ThingsTodo(uuid: "U1", title: "Buy milk"), ThingsTodo(uuid: "U2", title: "Buy tiles", projectUUID: "P1")],
                projects: [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")])
        }

        #expect(output.errLines.contains { $0.contains("Buy milk") })
    }
}

extension StateDirectoryEnvironmentTests {
    @Test func onlyTheFirstFiveFailuresArePrinted() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let todos = (1...7).map { ThingsTodo(uuid: "U\($0)", title: "to-do \($0)") }
        let store = InMemoryReminders()
        store.failingWrites = Set(todos.map(\.title))
        let output = FakeOutput()

        _ = try await sync(store, output, todos: todos)

        #expect(output.errLines.filter { $0.hasPrefix("Failed to") }.count == 5)
        #expect(output.errLines.last == "and 2 more")
    }
}

private let openProject = ThingsProject(uuid: "P1", title: "Website", status: "incomplete")
private let finishedProject = ThingsProject(uuid: "P1", title: "Website", status: "completed")

extension StateDirectoryEnvironmentTests {
    @Test func keepLinesAppearOnADryRunOnly() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        _ = try await sync(store, FakeOutput(), todos: [], projects: [openProject])
        let real = FakeOutput()
        let dry = FakeOutput()

        _ = try await sync(store, real, todos: [], projects: [openProject])
        _ = try await sync(store, dry, SyncOptions(dryRun: true), todos: [], projects: [openProject])

        #expect(!real.outLines.contains { $0.contains("keep") })
        #expect(dry.outLines.contains { $0.contains("keep") })
    }

    @Test func aRefusalPrintsOnARealRun() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        store.addReminder(titled: "hand-made", to: "CAL-P1")
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        let output = FakeOutput()

        _ = try await sync(store, output, todos: [], projects: [finishedProject])

        #expect(output.outLines.contains { $0.contains("refused") && $0.contains("foreign") })
    }

    @Test(arguments: [false, true]) func aRefusedListDeletionTakesOneLine(dryRun: Bool) async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Website")]), to: registryPath(root: dir))
        let output = FakeOutput()

        _ = try await sync(store, output, SyncOptions(dryRun: dryRun), todos: [], projects: [finishedProject])

        #expect(output.outLines.filter { $0.contains("'Website'") }.count == 1)
    }

    @Test func heldBackClosuresAreListedOnADryRunOnly() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [fallbackCalendar()])
        var items: [String: StateEntry] = [:]
        for i in 0...10 {
            items["U\(i)"] = StateEntry(reminderID: store.addReminder(titled: "old \(i)", to: "INBOX", mirroring: "U\(i)"), hash: "h")
        }
        try save(State(targetList: fallbackListTitle, items: items), to: inboxStatePath(root: dir))
        let real = FakeOutput()
        let dry = FakeOutput()

        _ = try await sync(store, dry, SyncOptions(dryRun: true), todos: [])
        _ = try await sync(store, real, todos: [])

        #expect(dry.outLines.filter { $0.contains("complete  U") }.count == 11)
        #expect(!real.outLines.contains { $0.contains("complete  U") })
    }

    @Test func theSummaryStartsWithTheTimeAndLeavesSkipsToTheUnchangedCount() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders()
        let todos = [ThingsTodo(uuid: "U1", title: "Buy milk")]
        _ = try await sync(store, FakeOutput(), todos: todos)
        let output = FakeOutput()
        let runner = SyncRunner(
            sink: store, calendarManager: store, output: output,
            now: { Date(timeIntervalSince1970: 1_798_759_560) }, timeZone: TimeZone(secondsFromGMT: 0)!
        )

        _ = try await runner.run(SyncOptions(), loadTodos: { todos }, loadProjects: { [] })

        #expect(output.outLines.last == "2026-12-31 23:26  nothing to do (1 unchanged)")
    }
}

extension StateDirectoryEnvironmentTests {
    @Test(arguments: [false, true]) func aListIsReportedDeletedOrForgottenOnlyWhenItIs(aReminderFails: Bool) async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let store = InMemoryReminders(lists: [
            CalendarRef(id: "CAL-P1", title: "Done"), CalendarRef(id: "CAL-P3", title: "Open"), fallbackCalendar(),
        ])
        store.failingWrites = aReminderFails ? ["Buy milk"] : []
        let registered = [
            "P1": RegistryEntry(calendarID: "CAL-P1", title: "Done"),
            "P2": RegistryEntry(calendarID: "CAL-P3", title: "Shared"),
            "P3": RegistryEntry(calendarID: "CAL-P3", title: "Open"),
        ]
        try save(Registry(projects: registered), to: registryPath(root: dir))
        let output = FakeOutput()

        _ = try await sync(
            store, output, SyncOptions(allowListDeletion: true), todos: [ThingsTodo(uuid: "U1", title: "Buy milk")],
            projects: [
                ThingsProject(uuid: "P1", title: "Done", status: "completed"),
                ThingsProject(uuid: "P2", title: "Shared", status: "completed"),
                ThingsProject(uuid: "P3", title: "Open", status: "incomplete"),
            ])

        #expect(output.outLines.contains { $0.contains("delete_list") } == !aReminderFails)
        #expect(output.outLines.contains { $0.contains("forget_list") } == !aReminderFails)
    }
}

extension StateDirectoryEnvironmentTests {
    @Test(arguments: ["projects/P1.json", "inbox.json"])
    func aCorruptStateFileStopsTheRunBeforeAnyListChanges(file: String) async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        try save(Registry(projects: ["P1": RegistryEntry(calendarID: "CAL-P1", title: "Old name")]), to: registryPath(root: dir))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("projects"), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dir.appendingPathComponent(file))
        // P1's list needs a rename, P2 has no list, and there is no Inbox list.
        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Old name")])
        let runner = SyncRunner(sink: FakeSyncSink(), calendarManager: manager, output: FakeOutput())

        await #expect(throws: StateError.self) {
            _ = try await runner.run(
                SyncOptions(),
                loadTodos: { [] },
                loadProjects: {
                    [
                        ThingsProject(uuid: "P1", title: "Website", status: "incomplete"),
                        ThingsProject(uuid: "P2", title: "Travel", status: "incomplete"),
                    ]
                }
            )
        }

        #expect(manager.created == [])
        #expect(manager.renamed.isEmpty)
    }
}
