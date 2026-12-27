import Foundation

/// `2026-12-27 10:14`, for log lines. Always Gregorian, whatever calendar the
/// Mac is set to.
public func timestamp(_ date: Date, in timeZone: TimeZone = .current) -> String {
    let parts = gregorianCalendar(in: timeZone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!)
}

func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar
}
