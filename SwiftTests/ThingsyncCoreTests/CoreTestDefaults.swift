@testable import ThingsyncCore

// Core has no defaults for these, so the EventKit code can't leave one out by
// accident. Tests that don't care about them get one here.

extension CalendarScan {
    init(calendarID: String, title: String, marked: [String: String], hasForeignReminder: Bool) {
        self.init(calendarID: calendarID, title: title, marked: marked, plainLinks: [], hasForeignReminder: hasForeignReminder)
    }
}

extension ReminderSinking {
    func contents(_ identifiers: [String]) -> [String: ReminderContents] { [:] }
}

/// The day the planner tests run on.
let testToday = YearMonthDay(year: 2026, month: 12, day: 27)!

/// `plan` on `testToday`.
func plan(
    todos: some Sequence<ThingsTodo>, items: [String: StateEntry], markers: [String: ReminderLocation], live: [String: String],
    contents: [String: ReminderContents], calendarForProject: [ProjectKey: String], onDone: OnDone = .complete
) -> [SyncAction] {
    plan(
        todos: todos, items: items, markers: markers, live: live, contents: contents, calendarForProject: calendarForProject,
        today: testToday, onDone: onDone)
}

/// `plan` with every reminder holding exactly what its to-do would write.
func plan(
    todos: some Sequence<ThingsTodo>, items: [String: StateEntry], markers: [String: ReminderLocation], live: [String: String],
    calendarForProject: [ProjectKey: String], onDone: OnDone = .complete
) -> [SyncAction] {
    let todos = Array(todos)
    var contents: [String: ReminderContents] = [:]
    for todo in todos {
        guard let found = resolve(uuid: todo.uuid, cached: items[todo.uuid], markers: markers, live: live) else { continue }
        let payload = toPayload(todo, inProjectList: todo.projectUUID != nil)
        contents[found.reminderID] = ReminderContents(
            title: payload.title, notes: payload.notes, url: payload.url, dueDate: payload.dueDate.map { ReminderDate(day: $0) },
            startDate: payload.startDate.map { ReminderDate(day: $0) }, repeats: false, isCompleted: false)
    }
    return plan(
        todos: todos, items: items, markers: markers, live: live, contents: contents, calendarForProject: calendarForProject,
        onDone: onDone)
}
