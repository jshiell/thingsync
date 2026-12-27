/// The to-dos and projects of one run, loaded together: the first one asked
/// for loads both.
///
/// `@unchecked Sendable` for the cache alone, which a run reads from one
/// thread of control. `load` is checked.
public final class ThingsSnapshot: @unchecked Sendable {
    public typealias Contents = (todos: [ThingsTodo], projects: [ThingsProject])

    private let load: @Sendable () throws -> Contents

    private var loaded: Contents?

    public init(load: @escaping @Sendable () throws -> Contents) {
        self.load = load
    }

    public func todos() throws -> [ThingsTodo] {
        try contents().todos
    }

    public func projects() throws -> [ThingsProject] {
        try contents().projects
    }

    private func contents() throws -> Contents {
        if let loaded {
            return loaded
        }
        let contents = try load()
        loaded = contents
        return contents
    }
}
