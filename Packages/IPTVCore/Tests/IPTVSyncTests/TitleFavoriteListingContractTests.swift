#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-3a, Plan §30.d FL-V (mit Q8): **Vertrag** — für jeden Eintrag mit Identität sind die `memberIDs` genau die
/// **Vereinigung der Löschmengen aller beteiligten Decks**, also von `TitleFavoriteMembership.members` über das Deck jeder
/// Ankerform des Eintrags (Stream und Verzeichnis). Bei einem Eintrag nur einer Form ist das das Deck des Vertreters; ein
/// aus beiden Formen verschmolzener Eintrag braucht beide Decks (`verschmolzenerEintragIstDieVereinigungBeiderDecks`).
/// Angezeigte Mitglieder und Löschmenge von `off` sind damit dieselbe Regel. Alle Fixtures sind erfunden.
@MainActor
struct TitleFavoriteListingContractTests {
    /// Liest die Liste und prüft den Vertrag für jeden Eintrag mit Identität. Gibt die Lesung für weitere Aussagen zurück.
    @discardableResult
    private func verified(
        _ bed: FavoriteBed, locks: ContentLockSnapshot = .off, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> TitleFavoriteListing.Reading {
        let repository = ChannelCacheRepository.make(modelContainer: bed.container)
        let reading = try await repository.favoriteTitleListing(
            kind: bed.form.kind, sourceID: bed.source, locks: locks, mode: TitleListWorld.grouping
        )
        let rows = try bed.rows()
        for entry in reading.entries where entry.identity != nil {
            let entryID: String
            switch entry.representative {
            case .stream(let id): entryID = id
            case .series(_, let group): entryID = String((group ?? "").dropFirst())
            }
            let deck = try await bed.favoriteDeck(entry: entryID, locks: locks)
            let expected = Set(TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id))
            #expect(Set(entry.memberIDs) == expected, "Mitglieder gleich Löschmenge", sourceLocation: sourceLocation)
            #expect(entry.memberIDs.count == expected.count, sourceLocation: sourceLocation)
        }
        return reading
    }

    private func entry(_ reading: TitleFavoriteListing.Reading, _ id: String) -> TitleFavoriteListing.Entry? {
        reading.entries.first {
            switch $0.representative {
            case .stream(let value): value == id
            case .series(_, let group): group.map { String($0.dropFirst()) } == id
            }
        }
    }

    /// Gesperrte Zweitzeile: Die gesperrte Fassung fehlt; die freie ist Mitglied.
    @Test func gesperrteZweitzeile() async throws {
        let bed = try FavoriteBed()
        let first = try bed.favorite("11")
        try bed.favorite("12")
        let locks = FavoriteBed.locked(streams: ["12"], source: bed.source)
        let reading = try await verified(bed, locks: locks)
        #expect(reading.entries.count == 1)
        #expect(entry(reading, "11")?.memberIDs == [first])
    }

    /// Ausgeblendete Kategorie: Die Fassung ist eine eigene Karte ohne Identität und nicht Mitglied.
    @Test func ausgeblendeteKategorie() async throws {
        let bed = try FavoriteBed()
        try bed.channel("13", group: "Weg")
        try bed.hide("Weg")
        let visible = try bed.favorite("11")
        try bed.favorite("13")
        let reading = try await verified(bed)
        #expect(reading.entries.count == 2)
        #expect(entry(reading, "13")?.identity == nil)
        #expect(entry(reading, "11")?.memberIDs == [visible])
    }

    /// Sichtbare plus ausgeblendete Zeile desselben Streams: Mitglied.
    @Test func sichtbarePlusAusgeblendeteZeile() async throws {
        let bed = try FavoriteBed()
        try bed.channel("14", group: "Weg")
        try bed.channel("14")
        try bed.hide("Weg")
        try bed.favorite("11")
        try bed.favorite("14")
        let reading = try await verified(bed)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].memberIDs.count == 2)
    }

    /// Fremde gespeicherte Kennung: eigene Karte, kein Mitglied (K1).
    @Test func fremdeGespeicherteKennung() async throws {
        let bed = try FavoriteBed()
        let own = try bed.favorite("11")
        try bed.favorite("12", key: "t:fremd")
        let reading = try await verified(bed)
        #expect(reading.entries.count == 2)
        #expect(entry(reading, "12")?.identity == nil)
        #expect(entry(reading, "11")?.memberIDs == [own])
    }

    /// `##`-Gruppe des Anbieters: nie gelistet, nie Mitglied.
    @Test func anbieterMarkerGruppe() async throws {
        let bed = try FavoriteBed()
        try bed.channel("15", group: "## Werbung")
        try bed.favorite("11")
        try bed.favorite("15")
        let reading = try await verified(bed)
        #expect(entry(reading, "15")?.identity == nil)
    }

    /// Promo-Titel: nie gelistet, nie Mitglied.
    @Test func promoTitel() async throws {
        let bed = try FavoriteBed()
        let context = ModelContext(bed.container)
        context.insert(CachedChannel(
            streamID: "16", name: "#### Neu ab 2026 ####", groupTitle: "Frei", kind: .vod, sourceID: bed.source,
            generation: bed.generation, titleKey: bed.key
        ))
        try context.save()
        try bed.favorite("11")
        try bed.favorite("16")
        let reading = try await verified(bed)
        #expect(entry(reading, "16")?.identity == nil)
        #expect(entry(reading, "11")?.identity != nil)
    }

    /// Q8: Verzeichnis-Favoriten mit einer ausgeblendeten Gruppe: Die Fassung der ausgeblendeten Gruppe ist eine eigene
    /// Karte; die andere ist Mitglied.
    @Test func verzeichnisMitAusgeblendeterGruppe() async throws {
        let bed = try FavoriteBed(form: .directory)
        try bed.hide(FavoriteBed.group(of: "12"))
        let visible = try bed.anchor("11")
        try bed.anchor("12")
        let reading = try await verified(bed)
        #expect(reading.entries.count == 2)
        #expect(entry(reading, "12")?.identity == nil)
        #expect(entry(reading, "11")?.memberIDs == [visible])
    }

    /// Gegenprobe zur Matrix: ohne Besonderheit sind beide Fassungen Mitglieder eines Eintrags.
    @Test(arguments: [TitleForm.film, .xtream, .directory]) func zweiFreieFassungenEinEintrag(form: TitleForm) async throws {
        let bed = try FavoriteBed(form: form)
        try bed.anchor("11")
        try bed.anchor("12")
        let reading = try await verified(bed)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].memberIDs.count == 2)
    }

    /// FL-V für den verschmolzenen Eintrag: Xtream-Serie `x` und M3U-Serie `m` desselben Titels sind **ein** Eintrag; seine
    /// Mitglieder sind die Vereinigung der Mitglieder beider Decks. Zwei weitere Zeilen desselben Titels dürfen **keine**
    /// Mitglieder sein: eine Xtream-Fassung mit fremder gespeicherter Kennung (K1) und eine M3U-Fassung aus ausgeblendeter
    /// Kategorie. Rot, wenn nur das Deck des Vertreters gilt (dann fehlt `m`) oder eine der Fremdzeilen aufgenommen wird.
    @Test func verschmolzenerEintragIstDieVereinigungBeiderDecks() async throws {
        let world = try TitleListWorld()
        world.row("x", name: "Testserie", key: "t:7", kind: .series)
        world.row("y", name: "Testserie", key: "t:7", kind: .series)
        world.dir("m", title: "Testserie", key: "t:7")
        world.dir("h", title: "Testserie", group: "Weg", key: "t:7")
        world.hide("Weg", kind: .series)
        let streamRow = world.star("x", kind: .series, at: 100)
        let directoryRow = world.star("", kind: .series, at: 200, seriesKey: "m", group: "G")
        let foreignKey = world.star("y", kind: .series, at: 300, storedKey: "t:fremd")
        let hiddenRow = world.star("", kind: .series, at: 400, seriesKey: "h", group: "Weg")
        let reading = try await world.listing(kind: .series)

        let merged = try #require(reading.entries.first { $0.identity == world.identity("t:7", kind: .series) })
        #expect(reading.entries.count == 3, "Verschmolzener Eintrag plus die beiden Fremdzeilen")
        #expect(merged.representative == .stream("x"))

        let repository = world.repository
        let source = world.source
        let rows = try world.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
        let streamDeck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(
                entry: .series(sourceID: source, streamID: "x"), locks: .off, userEnabled: true
            )
        }
        let directoryDeck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.seriesDirectoryDeck(
                entry: SeriesDirectoryRef(sourceID: source, groupTitle: "G", seriesKey: "m"), titleKey: "t:7",
                locks: .off, userEnabled: true
            )
        }
        var expected = Set<UUID>()
        for deck in [TitleFavoriteDeck.stream(try #require(streamDeck.deck)), .directory(try #require(directoryDeck.deck))] {
            expected.formUnion(TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id))
        }
        #expect(expected == [streamRow.id, directoryRow.id], "Orakel: genau je ein Mitglied je Deck")
        #expect(Set(merged.memberIDs) == expected, "Mitglieder gleich Vereinigung der Löschmengen beider Decks")
        #expect(merged.memberIDs.count == expected.count)
        #expect(!merged.memberIDs.contains(foreignKey.id) && !merged.memberIDs.contains(hiddenRow.id))
    }
}
#endif
