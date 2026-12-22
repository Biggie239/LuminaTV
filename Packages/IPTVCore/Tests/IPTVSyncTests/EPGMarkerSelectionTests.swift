import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2: „Der Altpool-Nachlauf bewertet ‚braucht den Altpool' mit
/// derselben Markerauswahl wie der Leseweg." Seit B-939 ist das `SourceMetaSelection`: jüngste Zeile
/// mit Marker, sonst jüngste Zeile — ohne Mehrdeutigkeit.
@Suite struct EPGMarkerSelectionTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func dto(_ title: String) -> CachedProgrammeDTO {
        CachedProgrammeDTO(channelTvgID: "tvg-1", title: title, start: start, stop: start.addingTimeInterval(900))
    }

    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let p: UUID
        let q: UUID
    }

    /// P hat zwei Meta-Zeilen: die ältere mit Marker, die jüngere ohne. Der Leser nimmt die jüngere
    /// und liest den Altpool. Q ist eine zweite Playlist.
    private func setUp(newerAt newer: Date, olderAt older: Date) throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let p = UUID()
        let q = UUID()
        try seedSource(sourceID: p, in: container)
        try seedSource(sourceID: q, in: container)
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: p, lastRefreshedAt: older, activeProgrammeGeneration: UUID()))
        context.insert(CachedSourceMeta(sourceID: p, lastRefreshedAt: newer))
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900), sourceID: nil
        ))
        try context.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        // Die Räumregeln gelten nur bei offenem Freigabeschalter (Plan §5.2 „Rückweg").
        cache.setSourcesGateForTesting(true)
        return Setup(container: container, cache: cache, p: p, q: q)
    }

    private func nowTitle(of sourceID: UUID, in container: ModelContainer) async throws -> String? {
        try await ProgrammeStore(modelContainer: container)
            .nowNext(tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(300)).now?.title
    }

    private func legacyCount(in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == nil })
        )
    }

    /// B-939 (vorher: „zählt nicht"): Ein Marker auf einer älteren Duplikatzeile ist der, den der
    /// Leser wählt. P liest also seine eigene Generation, nicht den Altpool — und der Nachlauf einer
    /// anderen Playlist darf den Altpool räumen, weil P ihn nicht braucht.
    @Test func aMarkerOnAnOlderMetaRowCountsForTheLegacyPool() async throws {
        let s = try setUp(newerAt: start.addingTimeInterval(100), olderAt: start)
        #expect(try await nowTitle(of: s.p, in: s.container) == nil, "der Leser liest die eigene Generation, nicht den Altpool")

        // Qs Import: Nachlauf mit `.reclaimIfUnneeded`.
        try await s.cache.replaceProgrammes(sourceID: s.q, [dto("Q")])
        #expect(try legacyCount(in: s.container) == 0, "kein Markerloser braucht den Altpool mehr")
    }

    @Test func theEmptyPathOfAnotherPlaylistReclaimsTheLegacyPoolForAMarkerOnAnOlderRow() async throws {
        let s = try setUp(newerAt: start.addingTimeInterval(100), olderAt: start)
        let order = try #require(try await s.cache.beginProgrammeAttempt(
            storeID: s.q, purpose: .import, at: start, orderGuard: s.cache.orderCheck
        ))
        try await s.cache.replaceProgrammes(order: order, [], epgOrigin: .set(nil), orderGuard: s.cache.orderCheck)
        #expect(try legacyCount(in: s.container) == 0)
    }

    /// Eine Playlist ohne jeden Marker (auf keiner Zeile) hält den Altpool weiter am Leben — das
    /// konservative Verhalten bleibt.
    @Test func aPlaylistWithoutAnyMarkerKeepsTheLegacyPool() async throws {
        let s = try setUp(newerAt: start.addingTimeInterval(100), olderAt: start)
        let context = ModelContext(s.container)
        for row in try context.fetch(FetchDescriptor<CachedSourceMeta>()) { row.activeProgrammeGeneration = nil }
        try context.save()
        #expect(try await nowTitle(of: s.p, in: s.container) == "Alt")

        try await s.cache.replaceProgrammes(sourceID: s.q, [dto("Q")])

        #expect(try legacyCount(in: s.container) == 1)
    }

    /// B-939 (vorher: „mehrdeutig, Altpool bleibt"): Bei Gleichstand mit einer Marker-Zeile ist die
    /// Wahl eindeutig — der Marker gewinnt, P braucht den Altpool nicht.
    @Test func aTieWithAMarkerRowResolvesToTheMarker() async throws {
        let s = try setUp(newerAt: start, olderAt: start)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) != nil)

        try await s.cache.replaceProgrammes(sourceID: s.q, [dto("Q")])

        #expect(try legacyCount(in: s.container) == 0)
    }

    @Test func theSelectionIsTheNewestRowWithAMarker() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let id = UUID()
        let marker = UUID()
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: id, lastRefreshedAt: start, activeProgrammeGeneration: UUID()))
        context.insert(CachedSourceMeta(sourceID: id, lastRefreshedAt: start.addingTimeInterval(5), activeProgrammeGeneration: marker))
        try context.save()

        #expect(try ProgrammeFetch.activeGeneration(sourceID: id, in: ModelContext(container)) == marker)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: UUID(), in: ModelContext(container)) == nil)
    }

    /// Legt die Übernahme E zu P an, mit zwei Meta-Zeilen für E (`markerOnOlder`: Marker auf der älteren
    /// Zeile samt eigener Sendung „E-Sendung"; sonst beide markerlos). Dazu eine Sendung „P-Sendung" in
    /// der Generation, die der Leser für P wählt.
    private func adopt(_ s: Setup, markerOnOlder: Bool) throws -> UUID {
        let adopted = UUID()
        let marker = markerOnOlder ? UUID() : nil
        let context = ModelContext(s.container)
        context.insert(EPGChangeRow(
            kind: .adopt, entryID: adopted, counter: 0, createdAt: start, displayName: "E",
            addressVersionID: UUID(), flag: true, sortIndex: 0, legacyPlaylistSourceID: s.p
        ).makeModel())
        context.insert(CachedSourceMeta(sourceID: adopted, lastRefreshedAt: start, activeProgrammeGeneration: marker))
        context.insert(CachedSourceMeta(sourceID: adopted, lastRefreshedAt: start.addingTimeInterval(100)))
        if let marker {
            context.insert(CachedProgramme(
                channelTvgID: "tvg-1", title: "E-Sendung", start: start, stop: start.addingTimeInterval(900),
                sourceID: adopted, generation: marker
            ))
        }
        let pGeneration = try ProgrammeFetch.activeGeneration(sourceID: s.p, in: context)
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "P-Sendung", start: start, stop: start.addingTimeInterval(900),
            sourceID: s.p, generation: pGeneration
        ))
        try context.save()
        return adopted
    }

    /// „Ersatz sichtbar" nutzt dieselbe Auswahl (B-939): Liegt der Marker von E auf einer älteren
    /// Zeile, sieht der Leser ihn — der Ersatz ist tatsächlich sichtbar, und die Anmeldung zum Räumen
    /// (R2) wird zugelassen.
    @Test func aReplacementWhoseMarkerSitsOnAnOlderRowIsVisible() async throws {
        let s = try setUp(newerAt: start.addingTimeInterval(100), olderAt: start)
        let adopted = try adopt(s, markerOnOlder: true)

        let facts = try EPGOrderState.read(in: ModelContext(s.container)).facts(playlist: s.p, in: ModelContext(s.container))
        #expect(facts.adoption == .enabled(effective: true, hasOwnMarker: true))
        #expect(facts.adoption.replacementVisible)
        #expect(try await s.cache.programmes(sourceID: adopted).map(\.title) == ["E-Sendung"], "der Ersatzbestand ist sichtbar")
        let clear = try await s.cache.beginProgrammeAttempt(
            storeID: s.p, purpose: .clear(.r2), at: start, orderGuard: s.cache.orderCheck
        )
        #expect(clear != nil, "R2 greift: Der Ersatz ist sichtbar")
    }

    /// Der Gegenfall mit Duplikaten: Zwei markerlose Meta-Zeilen des Ersatzes — er ist NICHT sichtbar.
    /// Die Anmeldung zum Räumen (R2) wird abgelehnt, der Anbieterbestand bleibt sichtbar.
    @Test func aReplacementWithTwoMarkerlessRowsIsNotVisibleAndR2IsRefused() async throws {
        let s = try setUp(newerAt: start.addingTimeInterval(100), olderAt: start)
        let adopted = try adopt(s, markerOnOlder: false)

        let facts = try EPGOrderState.read(in: ModelContext(s.container)).facts(playlist: s.p, in: ModelContext(s.container))
        #expect(facts.adoption == .enabled(effective: true, hasOwnMarker: false))
        #expect(try await s.cache.programmes(sourceID: adopted).isEmpty)
        let clear = try await s.cache.beginProgrammeAttempt(
            storeID: s.p, purpose: .clear(.r2), at: start, orderGuard: s.cache.orderCheck
        )
        #expect(clear == nil, "kein R2 ohne sichtbaren Ersatz")
        #expect(try await s.cache.programmes(sourceID: s.p).map(\.title) == ["P-Sendung"], "der Anbieterbestand bleibt sichtbar")
    }
}
