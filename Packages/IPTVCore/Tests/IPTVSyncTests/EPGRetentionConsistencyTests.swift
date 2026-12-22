import Foundation
import Testing
import IPTVEPG
@testable import IPTVSync

/// Die Rückschau des Rasterfensters und die Aufbewahrung des Imports sind dieselbe Zahl.
@Suite struct EPGRetentionConsistencyTests {
    @Test func theRetentionCoversExactlyTheGridsPastSpan() {
        #expect(EPGRetention.pastWindow == EPGGridLayout.pastSpan)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = EPGGridLayout.window(anchor: EPGGridLayout.anchor(for: now))
        // Der Import behält ab `now − 12 h`; das Fenster beginnt höchstens 30 Minuten früher
        // (Anker abgerundet) — die Vergangenheit am linken Rand ist also nie durch den Import
        // abgeschnitten, nur durch den Anbieter.
        #expect(window.lowerBound <= EPGRetention.cutoff(now: now))
        #expect(EPGRetention.cutoff(now: now).timeIntervalSince(window.lowerBound) < EPGGridLayout.anchorStep)
    }
}
