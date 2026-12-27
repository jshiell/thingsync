@testable import ThingsyncCore

// Core has no defaults for these, so the EventKit code can't leave one out by
// accident. Tests that don't care about them get one here.

extension CalendarScan {
    init(calendarID: String, title: String, marked: [String: String], hasForeignReminder: Bool) {
        self.init(calendarID: calendarID, title: title, marked: marked, plainLinks: [], hasForeignReminder: hasForeignReminder)
    }
}
