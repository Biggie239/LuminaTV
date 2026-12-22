import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Bedienung und Eingriffe der Bühne `FavoritesBed` für die Tests des Entfernens (B-908 P6-3b-2).
extension FavoritesBed {
    /// Ein Katalogwechsel: startet einen neuen Lauf (der Zähler steht auch ohne Sperre im Auslöser).
    func changeCatalog() {
        DetailCatalogGeneration.shared.bump(sourceID: sourceID)
        parental.noteCatalogChanged()
    }

    func makeStampStale() throws {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        try container.mainContext.save()
    }

    func failMarkReads() {
        struct Failure: Error {}
        FavoritesProbe.hooks[sourceID]?.markRead = { _, _ in throw Failure() }
    }

    func hide(_ group: String) throws {
        container.mainContext.insert(HiddenGroup(sourceID: sourceID, kind: .vod, groupTitle: group))
        try container.mainContext.save()
    }

    /// Ein falscher PIN-Versuch: Der Sperrzähler steigt, der Sperrstand bleibt.
    func wrongPIN() async throws {
        let (epoch, revision) = (parental.lockEpoch, parental.revision)
        _ = await parental.verify(try #require(ParentalPIN("9999")))
        try #require(parental.lockEpoch == epoch, "Voraussetzung: kein Sperrwechsel")
        try #require(parental.revision != revision, "Voraussetzung: der Sperrzähler stieg")
    }

    /// Sperre A→B→A: Danach ist der Sperrstand wieder derselbe, der Sperrzähler aber ein anderer.
    func lockRoundTrip() async throws {
        let epochA = parental.lockEpoch
        parental.relock()
        _ = await parental.verify(try #require(ParentalPIN("1234")))
        try #require(parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
    }

    /// Das Deck des Titels „Moonlit Platform“ (Fassungen a und b) mit gemerkter Fassung `remembered`.
    func deck(remembered: String) -> GroupedEntryResult {
        func version(_ id: String, _ group: String) -> CachedChannelSnapshot {
            CachedChannelSnapshot(streamID: id, name: "Moonlit Platform", groupTitle: group, kind: .vod, sourceID: sourceID, titleKey: "t:1")
        }
        return .channels(
            TitleVersionDeck(
                entry: .film(sourceID: sourceID, streamID: "a"), scope: .init(sourceID: sourceID, kind: .vod, titleKey: "t:1"),
                generation: nil, versions: [version("a", "Frei"), version("b", "Movies EN")]
            ),
            remembered: remembered, downloaded: []
        )
    }

    /// Wartet, bis insgesamt `count` Ladeläufe der Titel-Liste begonnen haben.
    func waitUntilStarts(_ count: Int) async {
        while loadStarts < count, !expired { for await _ in events { break } }
    }

    func waitRemoved(_ count: Int) async {
        while removed.count < count, !expired { for await _ in events { break } }
    }

    /// Wartet, bis die Karten des jüngsten Laufs `condition` erfüllen.
    func waitCards(_ condition: ([String]) -> Bool) async {
        while !condition(cards), !expired { for await _ in events { break } }
    }

    /// Die Stream-Kennungen (bzw. Serienschlüssel) der Karten des jüngsten Laufs.
    var cards: [String] { (loaded.last?.cards ?? []).map { String($0.split(separator: "/").last ?? "") } }

    /// Entfernt die Karte (Kontextmenü) aus der Test-Task. Mit `writeGate` ist das Schreib-Tor der Auswahl offen: Der Task
    /// des Entfernens erbt die Öffnung (Muster `TitleFavoriteHostedSupport`).
    func remove(_ card: String, writeGate: Bool = true) throws {
        let shown = try #require(loaded.last)
        let id = try #require(shown.cards.first { $0.hasSuffix("/\(card)") })
        if writeGate {
            TitleGroupingReleaseGate.$testOverride.withValue(true) { shown.remove(id) }
        } else {
            // Ausdrücklich zu (P7-5a): Der Test hängt nicht am Build-Wert.
            TitleGroupingReleaseGate.$testOverride.withValue(false) { shown.remove(id) }
        }
    }

    /// Die Favoritenzeilen aus dem Speicher: Stream-Kennung bzw. „dir:“ und Serienschlüssel, sortiert.
    var rows: [String] {
        ((try? ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>())) ?? []).map {
            $0.seriesKey.map { "dir:\($0)" } ?? $0.channelStreamID
        }.sorted()
    }

    /// Eine dritte Fassung des Titels (Katalogzeile und Stern), ohne Zähler zu bewegen.
    func addThirdVersion() throws {
        let generation = try currentGeneration()
        container.mainContext.insert(CachedChannel(
            streamID: "d", name: "Moonlit Platform", groupTitle: "Frei", kind: .vod, sourceID: sourceID,
            importOrder: 3, generation: generation, titleKey: "t:1"
        ))
        container.mainContext.insert(FavoriteChannel(channelStreamID: "d", sourceID: sourceID, kind: .vod))
        try container.mainContext.save()
    }

    func currentGeneration() throws -> UUID {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        return try #require(meta.activeChannelGeneration(for: kind))
    }

    /// Ein neuer Katalogstand der Art ohne Zähler: Das Deck von jetzt hat eine andere Generation als die Lesung.
    func replaceGeneration() throws {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        let generation = UUID()
        meta.setActiveChannelGeneration(generation, for: kind)
        // Ein vollständiger Katalogstand: Die Zeilen tragen die neue Generation, das Deck von jetzt ist also lesbar.
        for row in try container.mainContext.fetch(FetchDescriptor<CachedChannel>()) { row.generation = generation }
        try container.mainContext.save()
    }

    /// Die Kennung der M3U-Serie ändert sich ohne Zähler: Ihr Deck stimmt nicht mehr mit dem Ticket überein.
    func changeDirectoryTitleKey() throws {
        let row = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSeries>()).first)
        row.titleKey = "t:8"
        try container.mainContext.save()
    }

    /// Sperrt die Kategorie über den echten Weg des Modells (Sitzung öffnen, sperren, Sitzung schließen).
    func lockGroup(_ title: String) async throws {
        let pin = try #require(ParentalPIN("1234"))
        #expect(await parental.verify(pin) == .verified)
        #expect(await parental.closeLock(group: HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: title), isRecognized: false))
        parental.relock()
    }

    func unlock() async throws {
        #expect(await parental.verify(try #require(ParentalPIN("1234"))) == .verified)
    }
}
#endif
