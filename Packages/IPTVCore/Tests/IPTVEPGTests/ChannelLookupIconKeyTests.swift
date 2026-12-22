import Testing
import Foundation
import IPTVModels
@testable import IPTVEPG

/// Der Schlüssel für das EPG-Icon eines Senders (B-904) entsteht ausschließlich aus dem Lookup.
@Suite struct ChannelLookupIconKeyTests {
    private let source = UUID()

    private func lookup(
        tvgID: String?, name: String, epgName: String? = nil, shift: Int? = nil
    ) throws -> LiveProgrammeLayout.ChannelLookup {
        try #require(LiveProgrammeLayout.channelLookup(
            tvgID: tvgID, name: name, epgName: epgName, shiftSeconds: shift
        ))
    }

    @Test func theKeyCarriesTheSourceTheCanonicalIdentifierAndTheNamesInPriorityOrder() throws {
        let key = try lookup(tvgID: "  Sport.One.DE ", name: "DE: Sport One HD", epgName: "Sport One")
            .iconKey(sourceID: source)
        #expect(key.sourceID == source)
        #expect(key.channelID == EPGChannelID.normalized("Sport.One.DE"))
        #expect(key.channelID == "sport.one.de")
        // `tvg-name` vor Anzeigename — dieselbe Reihenfolge wie beim Programm.
        #expect(key.channelNames == ["Sport One", "DE: Sport One HD"])
    }

    /// Zwei Schreibweisen derselben kanonischen Kennung ergeben denselben Icon-Schlüssel, obwohl
    /// ihre Lookups (rohe Kennung) verschieden sind: Das Logo hängt an der Kennung, nicht an der
    /// Schreibweise des Anbieters.
    @Test func differentSpellingsOfTheSameIdentifierShareOneIconKey() throws {
        let gross = try lookup(tvgID: "ARD.de", name: "Das Erste")
        let klein = try lookup(tvgID: "ard.de", name: "Das Erste")
        #expect(gross != klein)
        #expect(gross.iconKey(sourceID: source) == klein.iconKey(sourceID: source))
    }

    @Test func theTimeShiftIsNotPartOfTheIconKey() throws {
        let ohne = try lookup(tvgID: "ard.de", name: "Das Erste", shift: nil)
        let mit = try lookup(tvgID: "ard.de", name: "Das Erste", shift: 3600)
        #expect(ohne.iconKey(sourceID: source) == mit.iconKey(sourceID: source))
    }

    @Test func aChannelWithoutIdentifierKeepsItsNames() throws {
        let key = try lookup(tvgID: nil, name: "Sport One").iconKey(sourceID: source)
        #expect(key.channelID == nil)
        #expect(key.channelNames == ["Sport One"])
    }

    @Test func theSameChannelInTwoSourcesGetsTwoKeys() throws {
        let sender = try lookup(tvgID: "ard.de", name: "Das Erste")
        #expect(sender.iconKey(sourceID: UUID()) != sender.iconKey(sourceID: UUID()))
    }
}
