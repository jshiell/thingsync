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
    _ store: InMemoryReminders, _ options: SyncOptions = SyncOptions(), todos: [ThingsTodo], projects: [ThingsProject]
) async throws -> Int32 {
    try await SyncRunner(sink: store, calendarManager: store, output: RecordedOutput())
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

        let code = try await sync(store, SyncOptions(assumeYes: true), todos: [], projects: [closed(alpha), beta])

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

        try await sync(store, SyncOptions(dryRun: true, assumeYes: true), todos: [], projects: [closed(alpha), beta])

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
}
