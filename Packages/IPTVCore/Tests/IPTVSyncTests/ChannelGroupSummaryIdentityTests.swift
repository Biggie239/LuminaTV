import Testing
import Foundation
@testable import IPTVSync

/// B-849: Die Identität einer Kategorie-Zeile hängt an Quelle + Titel, nicht an der Position.
@Suite struct ChannelGroupSummaryIdentityTests {
    @Test func identityIsStableAcrossOrderAndCounts() {
        let source = UUID()
        let first = ChannelGroupSummary(sourceID: source, groupTitle: "Filme", channelCount: 3)
        let reloaded = ChannelGroupSummary(sourceID: source, groupTitle: "Filme", channelCount: 9, isFavorite: true)
        #expect(first.id == reloaded.id)
    }

    @Test func identityDistinguishesTitleSourceAndMissingTitle() {
        let sourceA = UUID()
        let sourceB = UUID()
        let ids = [
            ChannelGroupSummary(sourceID: sourceA, groupTitle: "Filme", channelCount: 1).id,
            ChannelGroupSummary(sourceID: sourceA, groupTitle: "Serien", channelCount: 1).id,
            ChannelGroupSummary(sourceID: sourceB, groupTitle: "Filme", channelCount: 1).id,
            ChannelGroupSummary(sourceID: sourceA, groupTitle: nil, channelCount: 1).id,
        ]
        #expect(Set(ids).count == ids.count)
    }
}
