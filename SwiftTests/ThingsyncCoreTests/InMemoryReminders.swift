import Foundation
@testable import ThingsyncCore

/// A Reminders store that remembers what was written to it, so a test can
/// run several syncs in a row and look at the end result.
final class InMemoryReminders: ReminderSinking, CalendarManaging {
    struct Reminder: Equatable {
        var calendarID: String
        var title: String
        var notes = ""
        var url: String?
        var dueDate: ReminderDate?
        var startDate: ReminderDate?
        var repeats = false
        var isCompleted = false

        /// The Things to-do its link names, or nil if it has no such link.
        var todoUUID: String? { uuidFromMarker(url) }

        mutating func write(_ payload: ReminderPayload) {
            title = payload.title
            notes = payload.notes
            url = payload.url
            dueDate = payload.dueDate.map { ReminderDate(day: $0) }
            startDate = payload.startDate.map { ReminderDate(day: $0) }
            repeats = false
            isCompleted = false
        }
    }

    private(set) var lists: [CalendarRef] = []
    private(set) var reminders: [String: Reminder] = [:]
    private(set) var createdReminders = 0
    private(set) var changedReminders = 0
    private var nextID = 0
    /// Titles of new reminders, and IDs of existing ones, whose writes fail.
    var failingWrites: Set<String> = []

    init(lists: [CalendarRef] = []) {
        self.lists = lists
    }

    /// Change a reminder as someone using the Reminders app would.
    func edit(_ identifier: String, _ body: (inout Reminder) -> Void) {
        guard var reminder = reminders[identifier] else { return }
        body(&reminder)
        reminders[identifier] = reminder
    }

    /// Leave every link as the version before stamping wrote it.
    func removeStamps() {
        for (id, reminder) in reminders {
            reminders[id]?.url = reminder.todoUUID.map { "things:///show?id=\($0)" }
        }
    }

    func listID(titled title: String) -> String? {
        lists.first { $0.title == title }?.id
    }

    /// Titles of the open reminders in the list titled `title`.
    func openReminders(inListTitled title: String) -> [String] {
        guard let id = listID(titled: title) else { return [] }
        return reminders.values.filter { $0.calendarID == id && !$0.isCompleted }.map(\.title).sorted()
    }

    @discardableResult
    func addReminder(titled title: String, to calendarID: String, mirroring todoUUID: String? = nil) -> String {
        let id = makeID("R")
        reminders[id] = Reminder(calendarID: calendarID, title: title, url: todoUUID.map(markerURL))
        return id
    }

    private func makeID(_ prefix: String) -> String {
        nextID += 1
        return "\(prefix)\(nextID)"
    }

    // MARK: CalendarManaging

    func allCalendars() -> [CalendarRef] { lists }

    func create(title: String) throws -> CalendarRef {
        let list = CalendarRef(id: makeID("L"), title: title)
        lists.append(list)
        return list
    }

    func rename(calendarID: String, to title: String) throws {
        let index = try indexOfList(calendarID)
        lists[index] = CalendarRef(id: calendarID, title: title)
    }

    func delete(calendarID: String) throws {
        lists.remove(at: try indexOfList(calendarID))
        reminders = reminders.filter { $0.value.calendarID != calendarID }
    }

    func scan(calendarIDs: [String]) async throws -> [CalendarScan] {
        calendarIDs.map { id in
            let contents = reminders.filter { $0.value.calendarID == id }
            var marked: [String: String] = [:]
            var plainLinks: Set<String> = []
            var hasForeignReminder = false
            for (reminderID, reminder) in contents {
                switch reminderOwner(link: reminder.url, isCompleted: reminder.isCompleted) {
                case .thingsync(let uuid):
                    if !reminder.isCompleted { marked[uuid] = reminderID }
                case .someoneElse(let plainLink):
                    if let plainLink { plainLinks.insert(plainLink) }
                    hasForeignReminder = true
                }
            }
            return CalendarScan(
                calendarID: id, title: lists.first { $0.id == id }?.title ?? "", marked: marked,
                plainLinks: plainLinks,
                hasForeignReminder: hasForeignReminder
            )
        }
    }

    private func indexOfList(_ calendarID: String) throws -> Int {
        guard let index = lists.firstIndex(where: { $0.id == calendarID }) else {
            throw RemindersError("no calendar with identifier \(calendarID)")
        }
        return index
    }

    // MARK: ReminderSinking

    func requestAccess() async throws {}

    func resolveLive(_ identifiers: [String]) -> [String: String] {
        let wanted = Set(identifiers)
        return reminders.filter { wanted.contains($0.key) }.mapValues(\.calendarID)
    }

    func contents(_ identifiers: [String]) -> [String: ReminderContents] {
        var result: [String: ReminderContents] = [:]
        for identifier in identifiers {
            guard let reminder = reminders[identifier] else { continue }
            result[identifier] = ReminderContents(
                title: reminder.title, notes: reminder.notes, url: reminder.url, dueDate: reminder.dueDate,
                startDate: reminder.startDate, repeats: reminder.repeats, isCompleted: reminder.isCompleted)
        }
        return result
    }

    func create(calendarID: String, payload: ReminderPayload) throws -> String {
        try failIfAsked(payload.title)
        _ = try indexOfList(calendarID)
        createdReminders += 1
        let id = addReminder(titled: payload.title, to: calendarID)
        reminders[id]?.write(payload)
        return id
    }

    func update(identifier: String, payload: ReminderPayload) throws {
        try change(identifier) { $0.write(payload) }
    }

    func move(identifier: String, calendarID: String, payload: ReminderPayload) throws {
        _ = try indexOfList(calendarID)
        try change(identifier) {
            $0.calendarID = calendarID
            $0.write(payload)
        }
    }

    func complete(identifier: String) throws {
        try change(identifier) {
            $0.repeats = false
            $0.isCompleted = true
        }
    }

    func delete(identifier: String) throws {
        try change(identifier) { _ in }
        reminders.removeValue(forKey: identifier)
    }

    private func failIfAsked(_ key: String) throws {
        if failingWrites.contains(key) {
            throw RemindersError("could not save reminder '\(key)'")
        }
    }

    private func change(_ identifier: String, _ body: (inout Reminder) -> Void) throws {
        try failIfAsked(identifier)
        guard var reminder = reminders[identifier] else {
            throw RemindersError("no reminder with identifier \(identifier)")
        }
        body(&reminder)
        changedReminders += 1
        reminders[identifier] = reminder
    }
}
