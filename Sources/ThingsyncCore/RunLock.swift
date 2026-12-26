import Foundation
#if canImport(Darwin)
    import Darwin
#endif

/// The lock that stops two runs overlapping could not be taken.
public enum RunLockError: Error, Equatable, CustomStringConvertible {
    case alreadyLocked(path: String)
    case unavailable(path: String, reason: String)

    public var description: String {
        switch self {
        case .alreadyLocked(let path):
            "another thingsync run is already running (it holds \(path)). If this keeps happening, check for a stuck thingsync process"
        case .unavailable(let path, let reason):
            "could not lock \(path): \(reason)"
        }
    }
}

public func runLockPath(root: URL? = nil) -> URL {
    (root ?? stateRoot()).appendingPathComponent("sync.lock")
}

/// Held for a whole run, so two runs never create the same reminders.
///
/// Uses `flock`, which the system releases when the process ends however it
/// ends, so a crash never leaves a stale lock. The file is never deleted:
/// that would let a third run lock a new file while a second still holds
/// the old one.
public final class RunLock {
    private var descriptor: Int32

    /// Takes the lock without waiting, creating the state folder if needed.
    public init(root: URL? = nil) throws {
        let path = runLockPath(root: root)
        do {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw RunLockError.unavailable(path: path.path, reason: error.localizedDescription)
        }

        descriptor = open(path.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw RunLockError.unavailable(path: path.path, reason: String(cString: strerror(errno)))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            release()
            throw code == EWOULDBLOCK
                ? RunLockError.alreadyLocked(path: path.path)
                : RunLockError.unavailable(path: path.path, reason: String(cString: strerror(code)))
        }
    }

    deinit { release() }

    public func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }
}
