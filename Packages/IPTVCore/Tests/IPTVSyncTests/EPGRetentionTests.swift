import Foundation
import Testing
@testable import IPTVSync

/// B-878 B1: die Aufbewahrungsgrenze des Imports.
@Suite struct EPGRetentionTests {
    @Test func theCutoffLiesTwelveHoursBeforeNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(EPGRetention.pastWindow == 12 * 3600)
        #expect(EPGRetention.cutoff(now: now) == now.addingTimeInterval(-12 * 3600))
    }
}
