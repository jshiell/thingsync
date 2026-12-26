import Foundation
import Testing
@testable import ThingsyncAdapters

private struct TimedOut: Error {}
private struct Broken: Error {}

/// Finishes after `seconds` whether or not its task is cancelled, like an
/// EventKit callback.
private func uncancellable(for seconds: TimeInterval) async -> String {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.resume(returning: "late") }
    }
}

@Test func aCallThatIgnoresCancellationStillTimesOut() async {
    let started = Date()

    await #expect(throws: TimedOut.self) {
        try await withTimeout(seconds: 0.1, error: TimedOut()) { await uncancellable(for: 2) }
    }

    #expect(Date().timeIntervalSince(started) < 1)
}

@Test func aCallThatFinishesInTimeReturnsItsResult() async throws {
    #expect(try await withTimeout(seconds: 5, error: TimedOut()) { 7 } == 7)
}

@Test func aCallsOwnErrorIsPassedOn() async {
    await #expect(throws: Broken.self) {
        try await withTimeout(seconds: 5, error: TimedOut()) { throw Broken() }
    }
}

@Test func aReplyAfterTheTimeoutIsIgnored() async throws {
    await #expect(throws: TimedOut.self) {
        try await withTimeout(seconds: 0.05, error: TimedOut()) { await uncancellable(for: 0.2) }
    }

    // Resuming a continuation twice would crash here.
    try await Task.sleep(nanoseconds: 300_000_000)
}
