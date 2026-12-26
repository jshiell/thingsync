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
}
