import Foundation
import Testing
@testable import ThingsyncCore

@Test func aTimestampIsTheDateAndTimeInTheGivenZone() throws {
    let lateOn31December = Date(timeIntervalSince1970: 1_798_759_560)  // 2026-12-31 23:26 UTC
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    let oneHourAhead = try #require(TimeZone(secondsFromGMT: 3600))

    #expect(timestamp(lateOn31December, in: utc) == "2026-12-31 23:26")
    #expect(timestamp(lateOn31December, in: oneHourAhead) == "2027-01-01 00:26")
}
