import Foundation
import Testing
@testable import IPTVModels

/// B-908 P6-7b-2: Die Prüfnaht zum Säen einer Titelkennung (nur DEBUG) setzt den Wert. Aufrufer und `#if DEBUG` hält `TitleGroupingWriteGateTests` fest.
@Suite struct FavoriteChannelDebugSeedTests {
    @Test func dieNahtSetztUndLoeschtDieKennung() {
        let row = FavoriteChannel(channelStreamID: "x", sourceID: UUID(), kind: .vod)
        #expect(row.titleKey == nil)
        row.debugSeedTitleKey("t:erfunden")
        #expect(row.titleKey == "t:erfunden")
        row.debugSeedTitleKey(nil)
        #expect(row.titleKey == nil)
    }
}
