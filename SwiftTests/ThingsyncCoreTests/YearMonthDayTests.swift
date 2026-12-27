import Foundation
import Testing
@testable import ThingsyncCore

@Test func aDayIsTheCalendarDateInTheGivenZone() throws {
    let lateOn31December = Date(timeIntervalSince1970: 1_798_759_560)  // 2026-12-31 23:26 UTC
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    let oneHourAhead = try #require(TimeZone(secondsFromGMT: 3600))

    #expect(YearMonthDay(lateOn31December, in: utc).iso == "2026-12-31")
    #expect(YearMonthDay(lateOn31December, in: oneHourAhead).iso == "2027-01-01")
}

@Test func daysCompareInCalendarOrder() throws {
    let days = try ["2025-12-31", "2026-01-31", "2026-02-01", "2026-02-02", "2027-01-01"].map { try #require(YearMonthDay(iso: $0)) }

    #expect(days.reversed().sorted() == days)
}
