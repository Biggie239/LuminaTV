import Foundation
import Testing
@testable import IPTVModels

/// B-930 V1.2: Die Soll-Laufzeit ist optional und additiv — jede bestehende Aufrufstelle bleibt gültig.
@Suite("MediaItem – Soll-Laufzeit")
struct MediaItemExpectedDurationTests {
    private func item(expected: TimeInterval? = nil) -> MediaItem {
        MediaItem(
            id: "1", title: "T", url: URL(string: "http://example.com/a.ts")!,
            streamType: .ts, kind: .onDemand, expectedDuration: expected
        )
    }

    @Test("Ohne Angabe ist die Soll-Laufzeit leer")
    func defaultIsNil() {
        let plain = MediaItem(
            id: "1", title: "T", url: URL(string: "http://example.com/a.ts")!,
            streamType: .ts, kind: .onDemand
        )
        #expect(plain.expectedDuration == nil)
    }

    @Test("Die Soll-Laufzeit wird übernommen und gehört zur Gleichheit")
    func carriedAndCompared() {
        #expect(item(expected: 5_400).expectedDuration == 5_400)
        #expect(item(expected: 5_400) != item(expected: nil))
    }
}
