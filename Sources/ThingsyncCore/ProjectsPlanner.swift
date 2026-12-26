/// The core decision for list identity: given Things' projects, the
/// registry and a picture of what Reminders already has, what should
/// happen to each project's list?
///
/// Pure by construction, same as `Planner.swift` is for reminders. Every
/// fact about the outside world is passed in as a `CalendarInfo`: which
/// calendars exist, which project UUIDs their contents attest to (the
/// global marker scan, joined against each to-do's project UUID by the
/// caller), and whether any reminder in them cannot be proven to be
/// thingsync's own.

/// How far a project read can fall short of the registry's known projects
/// before it looks like a failed or partial read rather than genuine
/// project closure. A registry with no entries yet is never implausible.
private let implausibleReadRatio = 0.5

public enum ListActionKind: String, Hashable, Sendable {
    case createList = "create_list"
    case renameList = "rename_list"
    case adoptList = "adopt_list"
    case deleteList = "delete_list"
    /// Drop a closed project's registry entry and state file, but leave the
    /// list itself alone because someone else is using it.
    case forgetList = "forget_list"
    case keep
}

public struct ListAction: Hashable, Sendable {
    public let kind: ListActionKind
    public let projectUUID: String
    public let title: String
    public let calendarID: String?
    /// Set only on a KEEP that stands in for a refusal, to delete a list or
    /// to give a project one: reported every run so it is never silently
    /// swallowed.
    public let reason: String?

    public init(kind: ListActionKind, projectUUID: String, title: String, calendarID: String? = nil, reason: String? = nil) {
        self.kind = kind
        self.projectUUID = projectUUID
        self.title = title
        self.calendarID = calendarID
        self.reason = reason
    }
}

/// One Reminders calendar, as seen from EventKit — pure data.
public struct CalendarInfo: Hashable, Sendable {
    public let calendarID: String
    public let title: String
    public let attestedProjectUUIDs: Set<String>
    public let hasForeignReminder: Bool

    public init(calendarID: String, title: String, attestedProjectUUIDs: Set<String> = [], hasForeignReminder: Bool = false) {
        self.calendarID = calendarID
        self.title = title
        self.attestedProjectUUIDs = attestedProjectUUIDs
        self.hasForeignReminder = hasForeignReminder
    }
}

/// The Inbox list belongs to to-dos with no project, so it is never a
/// project's list, whatever the registry or its contents say.
func isInboxList(_ calendar: CalendarInfo) -> Bool {
    calendar.title == fallbackListTitle
}

/// A list with the Inbox's title could never be told apart from the real
/// one, so a project with that title goes without and uses the Inbox.
func canHaveOwnList(_ project: ThingsProject) -> Bool {
    listTitle(for: project) != fallbackListTitle
}

private func readLooksImplausible(projects: [ThingsProject], registry: Registry) -> Bool {
    let known = registry.projects.count
    guard known > 0 else { return false }
    let seen = Set(projects.map(\.uuid)).count
    return Double(seen) < Double(known) * implausibleReadRatio
}

/// Find each open project's list, finishing every phase for all of them
/// before starting the next, so a weak match never beats a stronger one
/// just by coming first in Things' order.
///
/// 1. the saved calendar id, while it still resolves. Contents cannot
///    outrank it: one dragged reminder would hand the project another list.
///    If two projects saved the same one, the first keeps it;
/// 2. and 3. `matchUnownedLists`.
private func resolveCalendars(
    openProjects: [ThingsProject],
    registry: Registry,
    calendars: [CalendarInfo]
) -> [String: CalendarInfo] {
    let byID = Dictionary(uniqueKeysWithValues: calendars.map { ($0.calendarID, $0) })
    var resolved: [String: CalendarInfo] = [:]
    var kept: Set<String> = []

    for project in openProjects {
        guard let savedID = registry.projects[project.uuid]?.calendarID, let calendar = byID[savedID],
            kept.insert(savedID).inserted
        else { continue }
        resolved[project.uuid] = calendar
    }

    let recovered = matchUnownedLists(
        projects: openProjects.filter { resolved[$0.uuid] == nil },
        registeredTitles: registry.projects.mapValues(\.title),
        calendars: calendars,
        owned: Set(registry.projects.values.compactMap(\.calendarID))
    )
    return resolved.merging(recovered) { saved, _ in saved }
}

/// Match projects that have no usable saved id to lists nobody owns:
/// first by contents and title together, then by title alone.
///
/// A project absent from the result needs a new list.
func matchUnownedLists(
    projects: [ThingsProject],
    registeredTitles: [String: String],
    calendars: [CalendarInfo],
    owned: Set<String>
) -> [String: CalendarInfo] {
    var available = calendars.filter { !owned.contains($0.calendarID) && !isInboxList($0) }
    var matches: [String: CalendarInfo] = [:]

    func claim(_ calendar: CalendarInfo, for project: ThingsProject) {
        matches[project.uuid] = calendar
        available.removeAll { $0.calendarID == calendar.calendarID }
    }

    for project in projects {
        let recoverable = available.filter {
            $0.attestedProjectUUIDs.contains(project.uuid)
                && titleSupportsRecovery(of: $0, currentTitle: listTitle(for: project), registeredTitle: registeredTitles[project.uuid])
        }
        if let calendar = recoverable.min(by: { $0.calendarID < $1.calendarID }) {
            claim(calendar, for: project)
        }
    }

    // Title is the weakest signal, since Things allows duplicate project
    // titles: it must be unambiguous, and no other project's reminders may
    // be in the list.
    for project in projects where matches[project.uuid] == nil {
        let candidates = available.filter {
            $0.title == listTitle(for: project) && $0.attestedProjectUUIDs.isSubset(of: [project.uuid])
        }
        if candidates.count == 1 {
            claim(candidates[0], for: project)
        }
    }

    return matches
}

/// Markers alone never identify a list, since a reminder can be dragged
/// anywhere. The title must agree too, and an old title counts only while
/// nobody has added reminders of their own.
private func titleSupportsRecovery(of calendar: CalendarInfo, currentTitle: String, registeredTitle: String?) -> Bool {
    if calendar.title == currentTitle { return true }
    return calendar.title == registeredTitle && !calendar.hasForeignReminder
}

/// Decide what to do about every project's list, and every registered list
/// whose project is no longer open.
public func planLists(
    projects: some Sequence<ThingsProject>,
    registry: Registry,
    calendars: some Sequence<CalendarInfo>
) -> [ListAction] {
    let projectsArray = Array(projects)
    let calendarsArray = Array(calendars)
    let byID = Dictionary(uniqueKeysWithValues: calendarsArray.map { ($0.calendarID, $0) })
    let projectLists = calendarsArray.filter { !isInboxList($0) }
    let implausible = readLooksImplausible(projects: projectsArray, registry: registry)

    // Preserves the caller's project order, deliberately not keyed by a
    // Swift Dictionary: two same-titled projects must resolve their lists
    // in the order they were given, or duplicate-title cross-adoption
    // becomes nondeterministic instead of first-one-wins.
    let openProjects = projectsArray.filter { $0.status == "incomplete" }
    let openProjectUUIDs = Set(openProjects.map(\.uuid))
    let resolved = resolveCalendars(openProjects: openProjects.filter(canHaveOwnList), registry: registry, calendars: projectLists)
    var actions: [ListAction] = []

    for project in openProjects {
        let title = listTitle(for: project)

        guard canHaveOwnList(project) else {
            actions.append(
                ListAction(
                    kind: .keep, projectUUID: project.uuid, title: title,
                    reason: "a project with the Inbox list's title gets no list of its own; its to-dos go to the Inbox list"
                )
            )
            continue
        }

        guard let calendar = resolved[project.uuid] else {
            actions.append(ListAction(kind: .createList, projectUUID: project.uuid, title: title))
            continue
        }

        if registry.projects[project.uuid]?.calendarID != calendar.calendarID {
            actions.append(ListAction(kind: .adoptList, projectUUID: project.uuid, title: title, calendarID: calendar.calendarID))
        } else if calendar.title != title {
            actions.append(ListAction(kind: .renameList, projectUUID: project.uuid, title: title, calendarID: calendar.calendarID))
        } else {
            actions.append(ListAction(kind: .keep, projectUUID: project.uuid, title: title, calendarID: calendar.calendarID))
        }
    }

    var spokenFor = Set(resolved.values.map(\.calendarID))

    for projectUUID in registry.projects.keys.sorted() {
        if openProjectUUIDs.contains(projectUUID) { continue }
        let entry = registry.projects[projectUUID]!
        guard let calendarID = entry.calendarID, let calendar = byID[calendarID] else {
            // No live calendar to delete or refuse on; nothing to act on.
            continue
        }

        if implausible {
            actions.append(
                ListAction(
                    kind: .keep, projectUUID: projectUUID, title: calendar.title, calendarID: calendar.calendarID,
                    reason: "the Things project read looks implausibly empty; refusing all list deletions this run"
                )
            )
        } else if isInboxList(calendar) || spokenFor.contains(calendarID) {
            actions.append(ListAction(kind: .forgetList, projectUUID: projectUUID, title: calendar.title, calendarID: calendarID))
        } else if calendar.hasForeignReminder {
            actions.append(
                ListAction(
                    kind: .keep, projectUUID: projectUUID, title: calendar.title, calendarID: calendar.calendarID,
                    reason: "a foreign (hand-made) reminder is in this list; refusing to delete it"
                )
            )
        } else {
            spokenFor.insert(calendarID)
            actions.append(ListAction(kind: .deleteList, projectUUID: projectUUID, title: calendar.title, calendarID: calendar.calendarID))
        }
    }

    return actions
}
