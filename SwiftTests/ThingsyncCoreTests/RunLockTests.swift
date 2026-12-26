import Foundation
import Testing
@testable import ThingsyncCore

private func newStateFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

@Test func aSecondRunCannotTakeTheLock() throws {
    let root = newStateFolder()
    let first = try RunLock(root: root)
    defer { first.release() }

    #expect(throws: RunLockError.alreadyLocked(path: runLockPath(root: root).path)) { try RunLock(root: root) }
}

@Test func theLockCanBeTakenAgainOnceReleased() throws {
    let root = newStateFolder()
    try RunLock(root: root).release()

    try RunLock(root: root).release()
}

@Test func takingTheLockCreatesTheStateFolder() throws {
    let root = newStateFolder()

    let lock = try RunLock(root: root)
    defer { lock.release() }

    #expect(FileManager.default.fileExists(atPath: runLockPath(root: root).path))
}

@Test func aLockFileThatCannotBeOpenedIsNotReportedAsAnotherRun() throws {
    let root = newStateFolder()
    // A folder where the lock file should be.
    try FileManager.default.createDirectory(at: runLockPath(root: root), withIntermediateDirectories: true)

    let error = #expect(throws: RunLockError.self) { try RunLock(root: root) }

    guard case .unavailable = error else {
        Issue.record("expected .unavailable, got \(String(describing: error))")
        return
    }
}

@Test func lockErrorsAreReportedInPlainWords() {
    let busy = errorReport(for: RunLockError.alreadyLocked(path: "/x/sync.lock"))
    let broken = errorReport(for: RunLockError.unavailable(path: "/x/sync.lock", reason: "Permission denied"))

    #expect(busy?.code == 1)
    #expect(busy?.message.contains("already running") == true)
    #expect(busy?.message.contains("stuck") == true)
    #expect(broken?.code == 1)
    #expect(broken?.message.contains("Permission denied") == true)
}
