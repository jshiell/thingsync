import Foundation
import Testing
@testable import ThingsyncCore

private let day = YearMonthDay(year: 2026, month: 8, day: 25)!
private let payload = ReminderPayload(title: "Caf\u{E9}", notes: "one\ntwo", url: markerURL("U1"), dueDate: day, startDate: day)

/// A reminder as written from `payload`, with one thing changed.
private func differences(_ change: (inout ReminderContents) -> Void = { _ in }) -> [String] {
    var contents = ReminderContents(
        title: payload.title, notes: payload.notes, url: payload.url, dueDate: ReminderDate(day: day), startDate: ReminderDate(day: day),
        repeats: false, isCompleted: false)
    change(&contents)
    return contents.differences(from: payload)
}

@Test func anUntouchedReminderHasNoDifferences() {
    #expect(differences() == [])
}

@Test func eachComparedFieldIsNamed() {
    #expect(differences { $0.title = "renamed" } == ["title"])
    #expect(differences { $0.notes = nil } == ["notes"])
    #expect(differences { $0.url = "things:///show?id=U1" } == ["link"])
    #expect(differences { $0.dueDate = nil } == ["due date"])
    #expect(differences { $0.startDate = ReminderDate(day: YearMonthDay(year: 2026, month: 8, day: 26)!) } == ["start date"])
    #expect(differences { $0.repeats = true } == ["repeat"])
    #expect(differences { $0.isCompleted = true } == ["completion"])
    #expect(differences { $0.title = "renamed"; $0.isCompleted = true } == ["title", "completion"])
}

@Test func aTimeOfDayIsADifference() {
    #expect(differences { $0.dueDate = ReminderDate(day: day, hour: 9, minute: 30) } == ["due date"])
    #expect(differences { $0.startDate = ReminderDate(day: day, hour: 0, minute: 30) } == ["start date"])
}

@Test func midnightMeansNoTime() {
    #expect(differences { $0.startDate = ReminderDate(day: day, hour: 0, minute: 0) } == [])
}

@Test func lineEndingsAndAccentEncodingsAreNotDifferences() {
    #expect(differences { $0.notes = "one\r\ntwo" } == [])
    #expect(differences { $0.title = "Cafe\u{301}" } == [])
}

@Test func emptyAndMissingTextAreTheSame() {
    let bare = ReminderPayload(title: "", notes: "", url: markerURL("U1"))
    let contents = ReminderContents(
        title: nil, notes: nil, url: bare.url, dueDate: nil, startDate: nil, repeats: false, isCompleted: false)

    #expect(contents.differences(from: bare) == [])
}

@Test func aDateInAnotherCalendarIsReadAsGregorian() {
    var components = DateComponents(year: 2569, month: 8, day: 25, hour: 9, minute: 30)
    components.calendar = Calendar(identifier: .buddhist)

    #expect(ReminderDate(components) == ReminderDate(day: day, hour: 9, minute: 30))
}

@Test func dateOnlyComponentsHaveNoTime() {
    #expect(ReminderDate(DateComponents(year: 2026, month: 8, day: 25)) == ReminderDate(day: day))
    #expect(ReminderDate(DateComponents()) == nil)
}

@Test func convertingFromAnotherCalendarKeepsItsOwnTimeZonesWallClock() throws {
    // A zone well away from this Mac's, so a mix-up moves the time.
    var buddhist = Calendar(identifier: .buddhist)
    buddhist.timeZone = try #require(TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT() >= 0 ? -43_200 : 43_200))
    var components = DateComponents(year: 2569, month: 8, day: 25, hour: 9, minute: 30)
    components.calendar = buddhist

    #expect(ReminderDate(components) == ReminderDate(day: day, hour: 9, minute: 30))
}
