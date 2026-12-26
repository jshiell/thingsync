import Foundation

/// Runs `operation`, throwing `error` if it has not finished in `seconds`.
///
/// Returns at the deadline even if `operation` ignores cancellation, as an
/// EventKit call does when its callback never comes. A task group cannot do
/// this: it waits for every child before returning. The abandoned operation
/// is left running, and any late result is dropped.
func withTimeout<T>(
    seconds: TimeInterval, error: @escaping @autoclosure () -> Error, operation: @escaping () async throws -> T
) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let reply = FirstReply(continuation)
        let work = Task {
            do {
                reply.send(.success(try await operation()))
            } catch {
                reply.send(.failure(error))
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            reply.send(.failure(error()))
            work.cancel()
        }
    }
}

/// Resumes a continuation with the first reply and ignores the rest, since
/// resuming one twice is a crash.
private final class FirstReply<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func send(_ result: Result<T, Error>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}
