import Foundation

/// Reconstructs the registry and every state file from calendar contents.
///
/// Lists are matched to open projects by the same rule `sync` uses when it
/// has no saved id (`matchUnownedLists`), with one addition: a project whose
/// reminders are in several lists is reported rather than matched. Every
/// other case this cannot resolve -- an orphaned marker, a list matching no
/// open project -- is named and reported rather than silently guessed at.
public final class RebuildStateRunner {
    private let sink: ReminderSinking
    private let calendarManager: CalendarManaging
    private let output: Output

    public init(sink: ReminderSinking, calendarManager: CalendarManaging, output: Output) {
        self.sink = sink
        self.calendarManager = calendarManager
        self.output = output
    }

    public func run(
        loadTodos: () throws -> [ThingsTodo],
        loadProjects: () throws -> [ThingsProject]
    ) async throws -> Int32 {
        let lock = try RunLock()
        defer { lock.release() }

        try await sink.requestAccess()

        let projects = try loadProjects()
        let todos = try loadTodos()
        let todoByUUID = Dictionary(uniqueKeysWithValues: todos.map { ($0.uuid, $0) })

        let existingCalendars = calendarManager.allCalendars()
        let scans = try await calendarManager.scan(calendarIDs: existingCalendars.map(\.id))

        let unstamped = unstampedReminders(todos, in: scans)
        if !unstamped.isEmpty {
            refuse(unstamped)
            return 1
        }

        let lists = calendarInfos(existingCalendars: existingCalendars, scans: scans, todoByUUID: todoByUUID)
        let scanByID = Dictionary(uniqueKeysWithValues: scans.map { ($0.calendarID, $0) })

        let openProjects = projects.filter { $0.status == "incomplete" && canHaveOwnList($0) }
        let splitLists = listsOfSplitProjects(openProjects, lists: lists)
        let matches = matchUnownedLists(
            projects: openProjects.filter { splitLists[$0.uuid] == nil }, registeredTitles: [:], calendars: lists, owned: []
        )

        let regPath = registryPath()
        var registry = Registry()
        var recovered = 0
        var written: Set<String> = []

        for project in openProjects.sorted(by: { $0.uuid < $1.uuid }) {
            if let split = splitLists[project.uuid] {
                let names = split.map(\.title).sorted().map(pythonRepr).joined(separator: ", ")
                output.out(
                    "      split  project \(pythonRepr(project.title))'s markers are split across \(split.count) lists (\(names)); not recorded. The next sync uses the list with the project's title, or creates one, and moves the reminders there"
                )
                continue
            }
            guard let list = matches[project.uuid] else { continue }

            var items: [String: StateEntry] = [:]
            for (uuid, identifier) in scanByID[list.calendarID]!.marked where todoByUUID[uuid]?.projectUUID == project.uuid {
                items[uuid] = StateEntry(reminderID: identifier, hash: "")
            }
            let path = projectStatePath(project.uuid)
            try save(State(targetList: listTitle(for: project), items: items, projectUUID: project.uuid), to: path)
            written.insert(path.lastPathComponent)
            registry.projects[project.uuid] = RegistryEntry(calendarID: list.calendarID, title: list.title)
            recovered += items.count
        }

        let matchedIDs = Set(matches.values.map(\.calendarID))
        let splitIDs = Set(splitLists.values.joined().map(\.calendarID))
        var inboxCandidates: [CalendarScan] = []

        for list in lists where !matchedIDs.contains(list.calendarID) {
            let scan = scanByID[list.calendarID]!
            let holdsInboxTodos = scan.marked.keys.contains { uuid in todoByUUID[uuid].map { $0.projectUUID == nil } ?? false }

            if isInboxList(list) || (list.attestedProjectUUIDs.isEmpty && holdsInboxTodos) {
                inboxCandidates.append(scan)
            }
        }

        if inboxCandidates.count > 1 {
            let names = inboxCandidates.map(\.title).sorted().map(pythonRepr).joined(separator: ", ")
            output.out(
                "      split  to-dos with no project are marked across \(inboxCandidates.count) lists (\(names)); resolve by hand, then rebuild-state again"
            )
        } else if let scan = inboxCandidates.first {
            var items: [String: StateEntry] = [:]
            for (uuid, identifier) in scan.marked {
                guard let todo = todoByUUID[uuid], todo.projectUUID == nil else { continue }
                items[uuid] = StateEntry(reminderID: identifier, hash: "")
            }
            try save(State(targetList: fallbackListTitle, items: items, projectUUID: nil), to: inboxStatePath())
            written.insert(inboxStatePath().lastPathComponent)
            recovered += items.count
        }

        for scan in scans.sorted(by: { $0.title < $1.title }) {
            let orphans = scan.marked.keys.filter { todoByUUID[$0] == nil }.sorted()
            if orphans.isEmpty { continue }
            output.out(
                "     orphan  \(pythonRepr(scan.title)) has marker(s) for to-do(s) no longer in Things: \(orphans.joined(separator: ", ")) (the next sync closes them)"
            )
        }

        let accountedFor = matchedIDs.union(splitIDs).union(inboxCandidates.map(\.calendarID))
        for list in lists.sorted(by: { $0.title < $1.title }) where !accountedFor.contains(list.calendarID) {
            output.out("unattributed  \(pythonRepr(list.title)): not recognised as any open project's list; left as-is")
        }

        try save(registry, to: regPath)
        try removeStateFiles(except: written)
        output.out("")
        output.out("Recovered \(recovered) mappings across \(existingCalendars.count) lists into \(regPath.deletingLastPathComponent().path)")
        return 0
    }

    /// A file this rebuild didn't write is out of date, and may be the corrupt
    /// one it was run to replace.
    private func removeStateFiles(except written: Set<String>) throws {
        let projectsFolder = projectStatePath("any").deletingLastPathComponent()
        let projectFiles = (try? FileManager.default.contentsOfDirectory(at: projectsFolder, includingPropertiesForKeys: nil)) ?? []
        let stateFiles = projectFiles.filter { $0.pathExtension == "json" } + [inboxStatePath()]
        for file in stateFiles where !written.contains(file.lastPathComponent) && FileManager.default.fileExists(atPath: file.path) {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                throw StateError("failed to remove \(file.path): \(error.localizedDescription)")
            }
        }
    }

    /// Open to-dos whose only reminders have a link without a stamp. Recording
    /// nothing for them would have the next sync create them all again.
    private func unstampedReminders(_ todos: [ThingsTodo], in scans: [CalendarScan]) -> [(todo: ThingsTodo, list: String)] {
        let stamped = Set(scans.flatMap(\.marked.keys))
        return todos.filter { !stamped.contains($0.uuid) }.flatMap { todo in
            scans.filter { $0.plainLinks.contains(todo.uuid) }.map { (todo, $0.title) }
        }
    }

    private func refuse(_ unstamped: [(todo: ThingsTodo, list: String)]) {
        output.err("Refusing: nothing was written. thingsync no longer counts these reminders as its own, because their links have no stamp:")
        for (todo, list) in unstamped {
            output.err("  \(pythonRepr(todo.title)) in list \(pythonRepr(list))")
        }
        output.err(
            "For each, delete the reminder if thingsync made it (the next sync recreates it), or remove its link if you made it. Then run rebuild-state again."
        )
    }

    /// Every list holding a project's reminders, for the projects that have
    /// more than one. The Inbox list does not count: a to-do filed since the
    /// last sync is still in there.
    private func listsOfSplitProjects(_ projects: [ThingsProject], lists: [CalendarInfo]) -> [String: [CalendarInfo]] {
        var result: [String: [CalendarInfo]] = [:]
        for project in projects {
            let holding = lists.filter { !isInboxList($0) && $0.attestedProjectUUIDs.contains(project.uuid) }
            if holding.count > 1 { result[project.uuid] = holding }
        }
        return result
    }
}
