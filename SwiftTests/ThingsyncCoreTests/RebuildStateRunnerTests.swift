import Foundation
import Testing
@testable import ThingsyncCore

private final class FakeCalendarManager: CalendarManaging {
    private(set) var calendars: [CalendarRef]
    private var scansByID: [String: CalendarScan]

    init(calendars: [CalendarRef], scans: [CalendarScan] = []) {
        self.calendars = calendars
        scansByID = Dictionary(uniqueKeysWithValues: scans.map { ($0.calendarID, $0) })
    }

    func allCalendars() -> [CalendarRef] { calendars }
    func create(title: String) throws -> CalendarRef { CalendarRef(id: "NEW", title: title) }
    func rename(calendarID: String, to title: String) throws {}
    func delete(calendarID: String) throws {}

    func scan(calendarIDs: [String]) async throws -> [CalendarScan] {
        calendarIDs.map { id in
            scansByID[id] ?? CalendarScan(calendarID: id, title: calendars.first { $0.id == id }?.title ?? "", marked: [:], hasForeignReminder: false)
        }
    }
}

private final class FakeSink: ReminderSinking {
    func requestAccess() async throws {}
    func resolveLive(_ identifiers: [String]) -> [String: String] { [:] }
    func create(calendarID: String, payload: ReminderPayload) throws -> String { "" }
    func update(identifier: String, payload: ReminderPayload) throws {}
    func move(identifier: String, calendarID: String, payload: ReminderPayload) throws {}
    func complete(identifier: String) throws {}
    func delete(identifier: String) throws {}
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

extension StateDirectoryEnvironmentTests {
    @Test func aProjectsMarkersRecoverItsStateAndRegistryEntry() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let website = CalendarRef(id: "CAL-P1", title: "Website")
        let manager = FakeCalendarManager(
            calendars: [website, fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "CAL-P1", title: "Website", marked: ["U1": "R1"], hasForeignReminder: false),
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: [:], hasForeignReminder: false),
            ]
        )
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        let recovered = try load(from: projectStatePath("P1", root: dir), targetList: "Website", projectUUID: "P1")
        #expect(recovered.items == ["U1": StateEntry(reminderID: "R1", hash: "")])
        #expect(try load(from: registryPath(root: dir)).projects["P1"] == RegistryEntry(calendarID: "CAL-P1", title: "Website"))
    }

    @Test func anOrphanMarkerIsReportedAndExcluded() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let website = CalendarRef(id: "CAL-P1", title: "Website")
        let manager = FakeCalendarManager(
            calendars: [website, fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "CAL-P1", title: "Website", marked: ["U1": "R1", "GONE": "R9"], hasForeignReminder: false),
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: [:], hasForeignReminder: false),
            ]
        )
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: output)

        let code = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        let recovered = try load(from: projectStatePath("P1", root: dir), targetList: "Website", projectUUID: "P1")
        #expect(recovered.items == ["U1": StateEntry(reminderID: "R1", hash: "")])
        #expect(output.outLines.contains { $0.contains("GONE") && $0.contains("the next sync closes") })
    }

    @Test func anEmptyUnattributableListIsReportedNotSilentlyDropped() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let mystery = CalendarRef(id: "CAL-X", title: "Mystery List")
        let manager = FakeCalendarManager(
            calendars: [mystery, fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "CAL-X", title: "Mystery List", marked: [:], hasForeignReminder: false),
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: [:], hasForeignReminder: false),
            ]
        )
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: output)

        let code = try await runner.run(
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        #expect(output.outLines.contains { $0.contains("Mystery List") })
        #expect(try load(from: registryPath(root: dir)).projects["P1"] == nil)
    }

    @Test func aProjectsMarkersSplitAcrossTwoListsIsReportedNotSilentlyPicked() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let first = CalendarRef(id: "CAL-1", title: "Website")
        let second = CalendarRef(id: "CAL-2", title: "Website Copy")
        let manager = FakeCalendarManager(
            calendars: [first, second, fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "CAL-1", title: "Website", marked: ["U1": "R1"], hasForeignReminder: false),
                CalendarScan(calendarID: "CAL-2", title: "Website Copy", marked: ["U2": "R2"], hasForeignReminder: false),
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: [:], hasForeignReminder: false),
            ]
        )
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: output)

        let code = try await runner.run(
            loadTodos: {
                [
                    ThingsTodo(uuid: "U1", title: "a", projectUUID: "P1"),
                    ThingsTodo(uuid: "U2", title: "b", projectUUID: "P1"),
                ]
            },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(code == 0)
        let allOutput = output.outLines.joined(separator: "\n")
        #expect(allOutput.contains("Website") && allOutput.contains("Website Copy"))
        #expect(try load(from: registryPath(root: dir)).projects["P1"] == nil)
        #expect(!FileManager.default.fileExists(atPath: projectStatePath("P1", root: dir).path))
    }

    @Test func markersForTodosWithNoProjectRecoverIntoTheInbox() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(
            calendars: [fallbackCalendar()],
            scans: [CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: ["U1": "R1"], hasForeignReminder: false)]
        )
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "U1", title: "Buy milk")] },
            loadProjects: { [] }
        )

        #expect(code == 0)
        let recovered = try load(from: inboxStatePath(root: dir), targetList: fallbackListTitle, projectUUID: nil)
        #expect(recovered.items == ["U1": StateEntry(reminderID: "R1", hash: "")])
    }

    @Test func anInboxListHoldingAFiledTodoStaysTheInbox() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(
            calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: ["FILED": "R1", "LOOSE": "R2"], hasForeignReminder: false)
            ]
        )
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: FakeOutput())

        _ = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "FILED", title: "a", projectUUID: "P1"), ThingsTodo(uuid: "LOOSE", title: "b")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(try load(from: registryPath(root: dir)).projects["P1"]?.calendarID == "CAL-P1")
        let inbox = try load(from: inboxStatePath(root: dir), targetList: fallbackListTitle, projectUUID: nil)
        #expect(inbox.items == ["LOOSE": StateEntry(reminderID: "R2", hash: "")])
    }

    @Test func aPersonalListHoldingADraggedReminderIsLeftAlone() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(
            calendars: [CalendarRef(id: "MINE", title: "Personal"), fallbackCalendar()],
            scans: [CalendarScan(calendarID: "MINE", title: "Personal", marked: ["U1": "R1"], hasForeignReminder: true)]
        )
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: output)

        _ = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "U1", title: "a", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(try load(from: registryPath(root: dir)).projects["P1"] == nil)
        #expect(output.outLines.contains { $0.contains("Personal") && !$0.contains("no markers") })
    }

    @Test func anEmptyListTitledLikeAClosedProjectIsLeftAlone() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()])
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: output)

        _ = try await runner.run(
            loadTodos: { [] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "completed")] }
        )

        #expect(try load(from: registryPath(root: dir)).projects["P1"] == nil)
        #expect(output.outLines.contains { $0.contains("Website") })
    }

    @Test func aRebuildDuringAnotherRunWritesNothing() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let otherRun = try RunLock(root: dir)
        defer { otherRun.release() }
        let runner = RebuildStateRunner(
            sink: FakeSink(), calendarManager: FakeCalendarManager(calendars: [fallbackCalendar()]), output: FakeOutput())

        await #expect(throws: RunLockError.self) {
            try await runner.run(loadTodos: { [] }, loadProjects: { [] })
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["sync.lock"])
    }

    @Test func aFiledTodoStillInTheInboxDoesNotCountAsASplitProject() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(
            calendars: [CalendarRef(id: "CAL-P1", title: "Website"), fallbackCalendar()],
            scans: [
                CalendarScan(calendarID: "CAL-P1", title: "Website", marked: ["U1": "R1"], hasForeignReminder: false),
                CalendarScan(calendarID: "INBOX", title: fallbackListTitle, marked: ["FILED": "R2"], hasForeignReminder: false),
            ]
        )
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: FakeOutput())

        _ = try await runner.run(
            loadTodos: { [ThingsTodo(uuid: "U1", title: "a", projectUUID: "P1"), ThingsTodo(uuid: "FILED", title: "b", projectUUID: "P1")] },
            loadProjects: { [ThingsProject(uuid: "P1", title: "Website", status: "incomplete")] }
        )

        #expect(try load(from: registryPath(root: dir)).projects["P1"]?.calendarID == "CAL-P1")
    }
}

private func websiteScan(marked: [String: String] = [:], plainLinks: Set<String>) -> FakeCalendarManager {
    FakeCalendarManager(
        calendars: [CalendarRef(id: "CAL-P1", title: "Website")],
        scans: [
            CalendarScan(calendarID: "CAL-P1", title: "Website", marked: marked, plainLinks: plainLinks, hasForeignReminder: false)
        ])
}

private let tiles = ThingsTodo(uuid: "U1", title: "Buy tiles", projectUUID: "P1")
private let websiteProject = ThingsProject(uuid: "P1", title: "Website", status: "incomplete")

extension StateDirectoryEnvironmentTests {
    @Test func aRebuildBeforeLinksAreStampedIsRefusedAndWritesNothing() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let state = State(targetList: "Website", items: ["U1": StateEntry(reminderID: "R1", hash: "h")], projectUUID: "P1")
        try save(state, to: projectStatePath("P1", root: dir))
        let output = FakeOutput()
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: websiteScan(plainLinks: ["U1"]), output: output)

        let code = try await runner.run(loadTodos: { [tiles] }, loadProjects: { [websiteProject] })

        #expect(code == 1)
        #expect(try load(from: projectStatePath("P1", root: dir), targetList: "Website", projectUUID: "P1") == state)
        #expect(!FileManager.default.fileExists(atPath: registryPath(root: dir).path))
        let message = output.errLines.joined(separator: "\n")
        #expect(message.contains("'Buy tiles' in list 'Website'"))
        #expect(message.contains("delete the reminder"))
        #expect(message.contains("remove its link"))
    }

    @Test func aStampedReminderBesideAPlainOneDoesNotStopARebuild() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let runner = RebuildStateRunner(
            sink: FakeSink(), calendarManager: websiteScan(marked: ["U1": "R1"], plainLinks: ["U1"]), output: FakeOutput())

        let code = try await runner.run(loadTodos: { [tiles] }, loadProjects: { [websiteProject] })

        #expect(code == 0)
    }
}

private func rebuild(_ store: InMemoryReminders) async throws {
    _ = try await RebuildStateRunner(sink: store, calendarManager: store, output: FakeOutput())
        .run(loadTodos: { [tiles] }, loadProjects: { [websiteProject] })
}

extension StateDirectoryEnvironmentTests {
    @Test func aRebuildClearsACorruptFileItDidNotRewrite() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let paths = [projectStatePath("P1", root: dir), inboxStatePath(root: dir)]
        try FileManager.default.createDirectory(at: paths[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        for path in paths {
            try Data("not json".utf8).write(to: path)
        }
        let store = InMemoryReminders()

        try await rebuild(store)
        let code = try await SyncRunner(sink: store, calendarManager: store, output: FakeOutput())
            .run(SyncOptions(), loadTodos: { [tiles] }, loadProjects: { [websiteProject] })

        #expect(code == 0)
    }

    @Test func aRebuildLeavesTheLockAndUnknownFilesAlone() async throws {
        let dir = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let projectsFolder = projectStatePath("P1", root: dir).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: projectsFolder, withIntermediateDirectories: true)
        let unknown = [dir.appendingPathComponent("notes.txt"), projectsFolder.appendingPathComponent("notes.txt")]
        for path in unknown {
            try Data().write(to: path)
        }

        try await rebuild(InMemoryReminders())

        for path in unknown + [dir.appendingPathComponent("sync.lock")] {
            #expect(FileManager.default.fileExists(atPath: path.path))
        }
    }
}

extension StateDirectoryEnvironmentTests {
    @Test func aStampedReminderInAnotherListDoesNotStopARebuild() async throws {
        _ = tempStateDir()
        defer { unsetenv(stateDirEnvironmentVariable) }
        let manager = FakeCalendarManager(
            calendars: [CalendarRef(id: "CAL-P1", title: "Website"), CalendarRef(id: "MINE", title: "Personal")],
            scans: [
                CalendarScan(calendarID: "CAL-P1", title: "Website", marked: ["U1": "R1"], hasForeignReminder: false),
                CalendarScan(calendarID: "MINE", title: "Personal", marked: [:], plainLinks: ["U1"], hasForeignReminder: true),
            ])
        let runner = RebuildStateRunner(sink: FakeSink(), calendarManager: manager, output: FakeOutput())

        let code = try await runner.run(loadTodos: { [tiles] }, loadProjects: { [websiteProject] })

        #expect(code == 0)
    }
}
