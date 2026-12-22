import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayerSession

/// B-890: Der Player-Cache fordert die Beschreibung der laufenden Sendung an — über die
/// losgelöste Hintergrund-Task (nie als Hauptaktor-Lesung).
@MainActor
@Suite("PlayerNowNextCache – Beschreibung")
struct PlayerNowNextCacheDescriptionTests {
    @Test("Der Cache liefert die Beschreibung von laufender und folgender Sendung")
    func cacheCarriesTheDescription() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "das.de", title: "Jetzt", desc: "  Beschreibung jetzt \n",
            start: start, stop: start.addingTimeInterval(1800), sourceID: sourceID
        ))
        context.insert(CachedProgramme(
            channelTvgID: "das.de", title: "Danach", desc: "Beschreibung danach",
            start: start.addingTimeInterval(1800), stop: start.addingTimeInterval(3600), sourceID: sourceID
        ))
        try context.save()

        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "das.de", name: "Das", shiftSeconds: nil))
        await cache.loadIfNeeded(lookup, at: start.addingTimeInterval(60))

        let entry = try #require(cache.entry(for: lookup))
        #expect(entry.now?.title == "Jetzt")
        #expect(entry.now?.desc == "Beschreibung jetzt")
        #expect(entry.next?.desc == "Beschreibung danach")
    }

    /// Bleibt man auf demselben Sender, muss ein erneutes `loadIfNeeded` nach
    /// Sendungsende die neue Sendung samt (fehlender bzw. neuer) Beschreibung liefern — A mit
    /// Beschreibung → B ohne → C mit, ohne Senderwechsel.
    @Test("Natürlicher Sendungswechsel: A mit → B ohne → C mit Beschreibung")
    func naturalProgrammeChangeRefreshesTheDescription() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let context = ModelContext(container)
        let programmes: [(String, String?)] = [("A", "Text A"), ("B", nil), ("C", "Text C")]
        for (index, programme) in programmes.enumerated() {
            let begin = start.addingTimeInterval(TimeInterval(index) * 600)
            context.insert(CachedProgramme(
                channelTvgID: "das.de", title: programme.0, desc: programme.1,
                start: begin, stop: begin.addingTimeInterval(600), sourceID: sourceID
            ))
        }
        try context.save()

        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "das.de", name: "Das", shiftSeconds: nil))

        await cache.loadIfNeeded(lookup, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: lookup)?.now?.title == "A")
        #expect(cache.entry(for: lookup)?.now?.desc == "Text A")

        await cache.loadIfNeeded(lookup, at: start.addingTimeInterval(660))
        #expect(cache.entry(for: lookup)?.now?.title == "B")
        #expect(cache.entry(for: lookup)?.now?.desc == nil)

        await cache.loadIfNeeded(lookup, at: start.addingTimeInterval(1260))
        #expect(cache.entry(for: lookup)?.now?.title == "C")
        #expect(cache.entry(for: lookup)?.now?.desc == "Text C")
    }
}
