import ArgumentParser
import EventKit
import Foundation
import ThingsyncAdapters
import ThingsyncCore

extension OnDone: ExpressibleByArgument {}

@main
struct Thingsync: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "thingsync",
        abstract: "One-way mirror from Things 3 to Apple Reminders.",
        subcommands: [DoctorCommand.self, SyncCommand.self, RebuildStateCommand.self]
    )
}

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "doctor", abstract: "check the permissions thingsync needs")

    func run() async throws {
        let ancestry = processAncestry(pid: ProcessInfo.processInfo.processIdentifier, lookup: nativeProcLookup)
        let host = responsibleHost(ancestry, termProgram: ProcessInfo.processInfo.environment["TERM_PROGRAM"])
        let header = [
            "Responsible host process: \(host)",
            "  process chain: \(ancestry.isEmpty ? "unavailable" : ancestry.joined(separator: " ← "))",
            "  (privacy grants attach to this host, and so to everything you run from it)",
            "",
        ]
        let checks = [
            probeThingsDatabase(path: thingsDatabasePath()),
            remindersCheck(status: remindersAuthorizationStatus(), host: host),
        ]
        let (lines, code) = report(checks)
        print((header + lines).joined(separator: "\n"))
        throw ExitCode(code)
    }
}

/// Both reads in one transaction, so a run sees Things as it was at one moment.
private func thingsSnapshot(of database: ThingsDatabase) -> ThingsSnapshot {
    ThingsSnapshot {
        try database.inOneRead {
            (todos: try loadTodos(reader: database), projects: try loadProjects(reader: database))
        }
    }
}

struct SyncCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "sync", abstract: "mirror open Things to-dos into one Reminders list per project")

    @Option(name: .long, help: "restrict this run to one project's list, by title")
    var project: String?

    @Flag(name: .long, help: "print the plan and write nothing")
    var dryRun = false

    @Option(name: .long, help: "what to do with reminders whose to-do is no longer open")
    var onDone: OnDone = .complete

    @Flag(name: .long, help: "authorise completing or deleting more than 10 reminders")
    var allowBulk = false

    @Flag(name: .long, help: "authorise deleting the lists of projects that are no longer open")
    var allowListDeletion = false

    @MainActor
    func run() async throws {
        let store = EKEventStore()
        let sink = EventKitRemindersStore(store: store)
        let manager = EventKitCalendarManager(store: store)
        let runner = SyncRunner(sink: sink, calendarManager: manager, output: StandardOutput())
        let options = SyncOptions(project: project, dryRun: dryRun, onDone: onDone, allowBulk: allowBulk, allowListDeletion: allowListDeletion)

        do {
            let database = try ThingsDatabase(path: thingsDatabasePath())
            let things = thingsSnapshot(of: database)
            let code = try await runner.run(
                options,
                loadTodos: { @Sendable in try things.todos() },
                loadProjects: { @Sendable in try things.projects() }
            )
            throw ExitCode(code)
        } catch let error as ExitCode {
            throw error
        } catch {
            if let (message, code) = errorReport(for: error) {
                StandardOutput().err(message)
                throw ExitCode(code)
            }
            throw error
        }
    }
}

struct RebuildStateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rebuild-state",
        abstract: "reconstruct state by scanning every thingsync Reminders list for markers"
    )

    @MainActor
    func run() async throws {
        let store = EKEventStore()
        let sink = EventKitRemindersStore(store: store)
        let manager = EventKitCalendarManager(store: store)
        let runner = RebuildStateRunner(sink: sink, calendarManager: manager, output: StandardOutput())

        do {
            let database = try ThingsDatabase(path: thingsDatabasePath())
            let things = thingsSnapshot(of: database)
            let code = try await runner.run(
                loadTodos: { @Sendable in try things.todos() },
                loadProjects: { @Sendable in try things.projects() }
            )
            throw ExitCode(code)
        } catch let error as ExitCode {
            throw error
        } catch {
            if let (message, code) = errorReport(for: error) {
                StandardOutput().err(message)
                throw ExitCode(code)
            }
            throw error
        }
    }
}
