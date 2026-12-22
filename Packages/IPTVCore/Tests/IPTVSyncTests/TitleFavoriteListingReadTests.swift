#if DEBUG
import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-3a, Plan §30.d FL4 bis FL13, N1-L1, N1-L2: Der Leser der Favoriten-Liste auf dem Aktor. Alle Fixtures sind
/// erfunden.
@MainActor
extension TitleListWorld {
    /// Eine Favoriten-Zeile mit festem Datum und, falls verlangt, gespeicherter Kennung (nur über den Trichter).
    @discardableResult
    func star(
        _ id: String, kind: ChannelKind = .vod, at seconds: TimeInterval, storedKey: String? = nil,
        seriesKey: String? = nil, group: String? = nil
    ) -> FavoriteChannel {
        let row = FavoriteChannel(
            channelStreamID: id, sourceID: source, kind: kind, seriesKey: seriesKey, seriesGroupTitle: group
        )
        row.addedAt = Date(timeIntervalSince1970: seconds)
        if let storedKey {
            TitleGroupingReleaseGate.$testOverride.withValue(true) { _ = SyncedTitleFields.fill(row, titleKey: storedKey) }
        }
        container.mainContext.insert(row)
        return row
    }

    var repository: ChannelCacheRepository { ChannelCacheRepository.make(modelContainer: container) }

    func listing(
        kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off, mode: TitleListMode = TitleListWorld.grouping,
        reader: ChannelFetch.GenerationReader? = nil, probe: TitleListAnchors.Probe? = nil
    ) async throws -> TitleFavoriteListing.Reading {
        try save()
        let repository = self.repository
        let source = self.source
        return try await TitleListAnchors.Probe.$current.withValue(probe) {
            try await repository.favoriteTitleListing(
                kind: kind, sourceID: source, locks: locks, mode: mode,
                seams: .init(generationReader: reader)
            )
        }
    }

    func baseChannels(kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off) async throws -> [CachedChannelSnapshot] {
        try await repository.favoriteChannelSnapshots(kind: kind, sourceIDs: [source], locks: locks)
    }
}

/// Die Einträge einer Lesung, nach Vertreter nachschlagbar (`FavoriteAnchor` ist nicht `Hashable`).
struct AnchorIndex {
    let entries: [TitleFavoriteListing.Entry]
    init(_ entries: [TitleFavoriteListing.Entry]) { self.entries = entries }
    subscript(anchor: FavoriteAnchor) -> TitleFavoriteListing.Entry? { entries.first { $0.representative == anchor } }
}

@MainActor
struct TitleFavoriteListingReadTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    // MARK: - FL4, FL5

    /// FL4: Die erste Zeile eines Titels ist nicht zeigbar (gesperrte Kategorie), die zweite schon: Diese vertritt.
    /// Rot, wenn der Titel fehlt.
    @Test func fl4ErsteZeileNichtZeigbarZweiteVertritt() async throws {
        world.row("a", group: "Gesperrt", order: 1)
        world.row("b", group: "G", order: 2)
        world.star("a", at: 200)
        world.star("b", at: 100)
        let reading = try await world.listing(locks: world.locked(["Gesperrt"]))
        #expect(reading.entries.map(\.representative) == [.stream("b")])
        #expect(reading.entries[0].identity == world.identity("t:1"))
        #expect(reading.entries[0].memberIDs.count == 1)
    }

    /// FL5: Keine Zeile zeigbar: kein Eintrag, keine Karte.
    @Test func fl5KeineZeigbareZeileKeinEintrag() async throws {
        world.row("a", group: "Gesperrt")
        world.star("a", at: 100)
        let reading = try await world.listing(locks: world.locked(["Gesperrt"]))
        #expect(reading.entries.isEmpty)
        #expect(reading.channels.isEmpty)
    }

    // MARK: - FL6

    /// FL6: Betriebsart aus, `.live` und „alles gesperrt“: wie die Basisleser, ungebündelt, ohne Klammer und ohne Abruf
    /// der Anker. Rot, wenn ein Ankerabruf vor der Betriebsart steht.
    @Test(arguments: [0, 1, 2]) func fl6WaechterAntwortenWieDieBasisleser(case caseIndex: Int) async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.row("l", kind: .live, order: 3)
        world.star("a", at: 200)
        world.star("b", at: 100)
        world.star("l", kind: .live, at: 50)
        let kind: ChannelKind = caseIndex == 1 ? .live : .vod
        let locks: ContentLockSnapshot = caseIndex == 2 ? .lockEverything : .off
        let mode = caseIndex == 0 ? TitleListWorld.ungrouped : TitleListWorld.grouping
        let fetches = TitleListCounter()
        let reads = TitleListCounter()
        let reading = try await world.listing(
            kind: kind, locks: locks, mode: mode, reader: world.countingReader(reads), probe: world.countingProbe(fetches)
        )
        let base = try await world.baseChannels(kind: kind, locks: locks)
        #expect(reading.channels == base)
        #expect(reading.entries.map(\.representative) == base.map { .stream($0.streamID) })
        #expect(reading.entries.allSatisfy { $0.identity == nil })
        #expect(reading.hiddenMark == nil)
        #expect(fetches.value == 0, "kein Ankerabruf")
        #expect(reads.value == 0, "keine Klammer")
    }

    // MARK: - FL7

    /// FL7: Unter Sperre zählt eine Zeile mit gesperrter Zweitzeile derselben Kennung nicht (Regel der Basisleser).
    @Test func fl7GesperrteZweitzeileDerKennungFehlt() async throws {
        world.row("a", group: "G", order: 1)
        world.row("a", group: "Gesperrt", order: 2)
        world.row("b", group: "G", order: 3)
        world.star("a", at: 200)
        world.star("b", at: 100)
        let reading = try await world.listing(locks: world.locked(["Gesperrt"]))
        #expect(reading.entries.map(\.representative) == [.stream("b")])
        #expect(reading.channels.map(\.streamID) == ["b"])
    }

    // MARK: - FL8

    /// FL8: Die Lesung trägt Generation und Marke des eigenen Versuchs; eine Klammer liest die Generation zweimal.
    /// Rot, wenn Marke oder Generation aus einer zweiten Lesung stammen.
    @Test func fl8LesungTraegtGenerationUndMarkeDerEigenenKlammer() async throws {
        world.row("a")
        world.hide("Weg")
        world.star("a", at: 100)
        let reads = TitleListCounter()
        let reading = try await world.listing(reader: world.countingReader(reads))
        #expect(reading.generation == world.generation)
        #expect(reading.hiddenMark == [HiddenGroupKey(sourceID: world.source, kind: .vod, groupTitle: "Weg")])
        #expect(reads.value == 2, "eine Klammer, ein Versuch")
    }

    // MARK: - FL9

    /// FL9: M3U: zwei Verzeichnis-Favoriten gleicher Kennung ergeben einen Eintrag (Verzeichnisform, keine Stream-Form).
    @Test func fl9ZweiVerzeichnisFavoritenEinEintrag() async throws {
        world.dir("s1", group: "G1", key: "t:9")
        world.dir("s1", group: "G2", key: "t:9")
        let older = world.star("", kind: .series, at: 100, seriesKey: "s1", group: "G1")
        let newer = world.star("", kind: .series, at: 200, seriesKey: "s1", group: "G2")
        let reading = try await world.listing(kind: .series)
        #expect(reading.series.count == 2)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == world.identity("t:9", kind: .series))
        #expect(reading.entries[0].representative == .series(seriesKey: "s1", groupTitle: "G1"))
        #expect(reading.entries[0].memberIDs == [older.id, newer.id])
        #expect(reading.hiddenMark != nil)
    }

    // MARK: - FL10

    /// FL10: 501 zeigbare Favoriten: die 500 der Basis. Ohne Dubletten liefert `read` in beiden Sperrzuständen dieselben
    /// Einträge in derselben Reihenfolge wie der Basisleser. Rot, wenn der Deckel fehlt oder die Reihenfolge von der
    /// Basis abweicht. (Der Tausch der beiden Helfer ist hier nicht sichtbar: FL4, FL5, FL7 und FL-V decken ihn.)
    @Test(arguments: [false, true]) func fl10DeckelUndReihenfolgeWieDieBasisleser(enforcing: Bool) async throws {
        for index in 0..<501 {
            world.row("s\(index)", key: "t:\(index)", order: index)
            world.star("s\(index)", at: TimeInterval(1_000 + index))
        }
        let locks: ContentLockSnapshot = enforcing ? world.locked(["Unbeteiligt"]) : .off
        let reading = try await world.listing(locks: locks)
        let base = try await world.baseChannels(locks: locks)
        #expect(base.count == 500)
        #expect(reading.channels == base)
        #expect(reading.entries.map(\.representative) == base.map { .stream($0.streamID) })
        #expect(reading.entries.allSatisfy { $0.identity != nil })
    }

    // MARK: - FL11, FL12, FL13

    /// FL11: Eine Fassung in ausgeblendeter Kategorie ist eine eigene Karte, kein Mitglied und nie Vertreter.
    @Test func fl11FassungInAusgeblendeterKategorieIstEigeneKarte() async throws {
        world.row("a", group: "Weg", order: 1)
        world.row("b", group: "G", order: 2)
        world.hide("Weg")
        let hidden = world.star("a", at: 100)
        let visible = world.star("b", at: 200)
        let reading = try await world.listing()
        let byAnchor = AnchorIndex(reading.entries)
        #expect(reading.entries.count == 2)
        #expect(byAnchor[.stream("a")]?.identity == nil)
        #expect(byAnchor[.stream("a")]?.memberIDs == [hidden.id])
        #expect(byAnchor[.stream("b")]?.identity == world.identity("t:1"))
        #expect(byAnchor[.stream("b")]?.memberIDs == [visible.id], "die ausgeblendete Fassung ist kein Mitglied")
    }

    /// FL12: Ein Stream mit einer ausgeblendeten und einer sichtbaren Zeile ist Mitglied.
    @Test func fl12StreamMitSichtbarerZweitzeileIstMitglied() async throws {
        world.row("a", group: "Weg", order: 1)
        world.row("a", group: "G", order: 2)
        world.hide("Weg")
        world.star("a", at: 100)
        let reading = try await world.listing()
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == world.identity("t:1"))
    }

    /// FL13: Eine gespeicherte fremde Kennung macht die Zeile zur eigenen Karte (K1).
    @Test func fl13FremdeGespeicherteKennungIstEigeneKarte() async throws {
        world.row("a", order: 1)
        world.star("a", at: 100, storedKey: "t:fremd")
        let reading = try await world.listing()
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == nil)
        #expect(reading.channels.map(\.streamID) == ["a"], "die Karte bleibt wie heute")
    }

    /// FL13 (Verzeichnis): Eine gespeicherte fremde Kennung auf einer M3U-Favoritenzeile macht sie zur eigenen Karte (K1);
    /// die andere Fassung desselben Titels bleibt Mitglied. Rot, wenn die gespeicherte Kennung nicht verglichen wird.
    @Test func fl13FremdeKennungVerzeichnisIstEigeneKarte() async throws {
        world.dir("s1", group: "G1", key: "t:9")
        world.dir("s1", group: "G2", key: "t:9")
        let own = world.star("", kind: .series, at: 100, seriesKey: "s1", group: "G1")
        world.star("", kind: .series, at: 200, storedKey: "t:fremd", seriesKey: "s1", group: "G2")
        let reading = try await world.listing(kind: .series)
        let byAnchor = AnchorIndex(reading.entries)
        #expect(reading.entries.count == 2)
        #expect(byAnchor[.series(seriesKey: "s1", groupTitle: "G2")]?.identity == nil)
        #expect(byAnchor[.series(seriesKey: "s1", groupTitle: "G1")]?.memberIDs == [own.id])
    }

    // MARK: - N1-L1

    /// N1-L1: Stempel nicht aktuell: Einträge wie die Basisleser, keiner mit Identität, keine Marke. Rot, wenn der
    /// Stempel-Rückweg die berechneten Identitäten übernimmt.
    @Test func n1L1StempelNichtAktuellGibtDieBasisleser() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.star("a", at: 200)
        world.star("b", at: 100)
        try world.setStamp(0)
        let fetches = TitleListCounter()
        let reading = try await world.listing(probe: world.countingProbe(fetches))
        let base = try await world.baseChannels()
        #expect(reading.channels == base)
        #expect(reading.entries.map(\.representative) == [.stream("a"), .stream("b")])
        #expect(reading.entries.allSatisfy { $0.identity == nil })
        #expect(reading.hiddenMark == nil)
        #expect(fetches.value == 0)
    }

    /// N1-L1, Fall „nachher“: Der Stempel wechselt mitten in der Lesung: dasselbe Ergebnis.
    @Test func n1L1StempelWechseltImLaufGibtDieBasisleser() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.star("a", at: 200)
        world.star("b", at: 100)
        let reading = try await world.listing(probe: world.flipStampOnFirstFetch(to: 0))
        #expect(reading.channels.map(\.streamID) == ["a", "b"])
        #expect(reading.entries.allSatisfy { $0.identity == nil })
        #expect(reading.hiddenMark == nil)
    }

    // MARK: - (B): der Helfer ohne Sperre wirft

    private struct ReadFailure: Error {}

    /// Der Helfer ohne Sperre in der Klammer des Aufrufers wirft einen Lesefehler, statt ihn zu verschlucken. Rot, wenn er
    /// `try?` benutzt: Dann käme „keine Zeile“ zurück und der Fehler sähe wie „Zeile nicht gelistet“ aus.
    @Test func resolveUnlockedFavoritesWirftLesefehler() async throws {
        world.row("a")
        try world.save()
        let (repository, source, generation) = (world.repository, world.source, world.generation)
        let keys = [FavoriteLookupKey(streamID: "a", sourceID: source)]
        await #expect(throws: ReadFailure.self) {
            _ = try await repository.resolveUnlockedFavorites(
                keys, scope: ChannelFetch.Scope(sourceID: source, kind: .vod, activeGeneration: generation),
                fetch: { _ in throw ReadFailure() }
            )
        }
    }

    /// **Verdrahtung:** Der Leser ruft den werfenden Helfer. Ein Lesefehler in den Kanal-Zeilen ohne Sperre kommt als
    /// Fehler beim Aufrufer an, statt als „Zeile nicht gelistet“ zu verschwinden. Rot, wenn der Leser stattdessen den
    /// Basisleser (`favoriteChannelSnapshots`, eigene Klammer, `try?`) ruft.
    @Test func derLeserReichtEinenLesefehlerOhneSperreDurch() async throws {
        world.row("a")
        world.star("a", at: 100)
        try world.save()
        let (repository, source) = (world.repository, world.source)
        await #expect(throws: ReadFailure.self) {
            _ = try await repository.favoriteTitleListing(
                kind: .vod, sourceID: source, locks: .off, mode: TitleListWorld.grouping,
                seams: .init(fetch: { _ in throw ReadFailure() })
            )
        }
    }

    /// Gegenprobe: Mit der echten Abfrage löst derselbe Helfer die Zeile auf (der Test oben hängt also am Fehler).
    @Test func resolveUnlockedFavoritesLoestOhneFehlerAuf() async throws {
        world.row("a")
        try world.save()
        let (repository, source, generation) = (world.repository, world.source, world.generation)
        let keys = [FavoriteLookupKey(streamID: "a", sourceID: source)]
        let snapshots = try await repository.resolveUnlockedFavorites(
            keys, scope: ChannelFetch.Scope(sourceID: source, kind: .vod, activeGeneration: generation)
        )
        #expect(snapshots.map(\.streamID) == ["a"])
    }
}
#endif
