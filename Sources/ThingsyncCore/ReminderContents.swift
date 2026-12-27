import Foundation

/// A reminder's due or start date as read back. Midnight means no time was set:
/// some dates read back that way without anyone setting one.
public struct ReminderDate: Hashable, Sendable {
    public let day: YearMonthDay
    public let hour: Int
    public let minute: Int

    public init(day: YearMonthDay, hour: Int = 0, minute: Int = 0) {
        self.day = day
        self.hour = hour
        self.minute = minute
    }

    /// Converts to the Gregorian calendar, whatever `components` are in.
    public init?(_ components: DateComponents) {
        var gregorian = Calendar(identifier: .gregorian)
        var source = components.calendar ?? gregorian
        // Both sides in one zone, or converting would move the time.
        source.timeZone = components.timeZone ?? source.timeZone
        gregorian.timeZone = source.timeZone
        var parts = components
        if source.identifier != .gregorian, let date = source.date(from: components) {
            parts = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        }
        guard let year = parts.year, let month = parts.month, let day = parts.day,
            let date = YearMonthDay(year: year, month: month, day: day)
        else { return nil }
        self.init(day: date, hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }
}

/// What a reminder holds now, for the parts thingsync writes. Alarms, flags and
/// priority are never read or touched.
public struct ReminderContents: Hashable, Sendable {
    public var title: String?
    public var notes: String?
    public var url: String?
    public var dueDate: ReminderDate?
    public var startDate: ReminderDate?
    public var repeats: Bool
    public var isCompleted: Bool

    public init(
        title: String?, notes: String?, url: String?, dueDate: ReminderDate?, startDate: ReminderDate?, repeats: Bool, isCompleted: Bool
    ) {
        self.title = title
        self.notes = notes
        self.url = url
        self.dueDate = dueDate
        self.startDate = startDate
        self.repeats = repeats
        self.isCompleted = isCompleted
    }

    /// The names of the parts that aren't as `payload` would write them.
    public func differences(from payload: ReminderPayload) -> [String] {
        let checks: [(String, Bool)] = [
            ("title", comparable(title) != comparable(payload.title)),
            ("notes", comparable(notes) != comparable(payload.notes)),
            ("link", url != payload.url),
            ("due date", dueDate != payload.dueDate.map { ReminderDate(day: $0) }),
            ("start date", startDate != payload.startDate.map { ReminderDate(day: $0) }),
            ("repeat", repeats),
            ("completion", isCompleted),
        ]
        return checks.filter(\.1).map(\.0)
    }

    /// Swift already treats two encodings of an accent as equal.
    private func comparable(_ text: String?) -> String {
        (text ?? "").replacingOccurrences(of: "\r\n", with: "\n")
    }
}
