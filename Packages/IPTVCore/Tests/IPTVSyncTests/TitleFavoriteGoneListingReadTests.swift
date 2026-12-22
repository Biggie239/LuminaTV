#if DEBUG
import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-7c-1a, Plan §30.q.7 GL1 bis GL13: Die Favoriten-Lesung mit **entfernten** Fassungen und der gebündelte Deck-Leser.
/// Eine entfernte Fassung ist eine Favoritenzeile mit gesetzter Kennung, deren Anker keine Katalogzeile führt. Alle Fixtures
/// sind erfunden; Ordnung nur über Zähler und Nähte, nie über Wartezeiten.
@MainActor
extension TitleListWorld {
    /// Eine Favoriten-Lesung, optional mit entfernten Fassungen; `steps` zählt die Schritte des Gone-Teils.
    func goneListing(
        kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off, mode: TitleListMode = TitleListWorld.grouping,
        includeGone: Bool = true, goneProbe: TitleFavoriteGoneRead.Probe? = nil, probe: TitleListAnchors.Probe? = nil,
        seams: ChannelCacheRepository.FavoriteListingSeams = .init()
    ) async throws -> TitleFavoriteListing.Reading {
        try save()
        let repository = self.repository
        let source = self.source
        return try await TitleListAnchors.Probe.$current.withValue(probe) {
            try await TitleFavoriteGoneRead.Probe.$current.withValue(goneProbe) {
                try await repository.favoriteTitleListing(
                    kind: kind, sourceID: source, locks: locks, mode: mode, includeGone: includeGone, seams: seams
                )
            }
        }
    }

    func stepLog(_ log: FavoriteTestLog) -> TitleFavoriteGoneRead.Probe {
        TitleFavoriteGoneRead.Probe(read: { log.add("\($0)") })
    }

    /// Die Stempelung des Serienverzeichnisses (sonst gilt die Heilung als offen und es gibt keine Menge).
    func stampDerivation() {
        container.mainContext.insert(CachedSeriesDerivation(sourceID: source, version: SeriesGrouping.derivationVersion))
    }
}

@MainActor
struct TitleFavoriteGoneListingReadTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    fileprivate func count(_ log: FavoriteTestLog, _ step: String) -> Int { log.all.filter { $0 == step }.count }

    // MARK: - GL1, GL1b: ohne Betriebsart oder ohne Schalter nichts

    /// GL1: `includeGone == false` ist bitgleich zur bisherigen Lesung und liest nichts vom Gone-Teil.
    @Test func gl1OhneIncludeGoneBitgleichUndZaehlnahtNull() async throws {
        world.row("a", order: 1)
        world.star("a", at: 200)
        world.star("x", at: 100, storedKey: "t:1")
        let log = FavoriteTestLog()
        let off = try await world.goneListing(includeGone: false, goneProbe: world.stepLog(log))
        let plain = try await world.listing()
        #expect(off == plain)
        #expect(log.all.isEmpty, "kein Schritt des Gone-Teils")
        #expect(off.entries.map(\.memberIDs.count) == [1], "die entfernte Zeile zählt nicht")
    }

    /// GL1b: `includeGone == true` ohne Betriebsart (Schalter aus, Live, „alles gesperrt“) liest nichts.
    @Test(arguments: [0, 1, 2]) func gl1bOhneBetriebsartLiestNichts(case index: Int) async throws {
        world.row("a", order: 1)
        world.row("l", kind: .live, order: 2)
        world.star("a", at: 200)
        world.star("x", at: 100, storedKey: "t:1")
        world.star("l", kind: .live, at: 50)
        let log = FavoriteTestLog()
        let kind: ChannelKind = index == 1 ? .live : .vod
        let mode = index == 0 ? TitleListWorld.ungrouped : TitleListWorld.grouping
        let locks: ContentLockSnapshot = index == 2 ? .lockEverything : .off
        let reading = try await world.goneListing(kind: kind, locks: locks, mode: mode, goneProbe: world.stepLog(log))
        let base = try await world.baseChannels(kind: kind, locks: locks)
        #expect(reading.channels == base)
        #expect(log.all.isEmpty)
    }

    // MARK: - GL2, GL3: Mitglied und Vertreter

    /// GL2: Eine entfernte Fassung neben einer gezeigten: ein Eintrag, Mitglieder beide, Ursprung die vorhandene Fassung.
    @Test func gl2EntfernteNebenGezeigterFassung() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        let shown = world.star("a", at: 200)
        let gone = world.star("x", at: 100, storedKey: "t:1")
        let entry = try #require(try await world.goneListing().entries.first)
        #expect(try await world.goneListing().entries.count == 1)
        #expect(entry.representative == .stream("a") && entry.representativeIsMember)
        #expect(Set(entry.memberIDs) == [shown.id, gone.id] && entry.memberIDs.first == shown.id)
        #expect(entry.origins[.stream] == .stream("a"))
        #expect(entry.sortDate == Date(timeIntervalSince1970: 100), "das früheste Datum aller Mitglieder")
    }

    /// GL3: Nur entfernte Fassungen: Vertreter ist die erste freie, gelistete Fassung; die Karte steht in `channels`.
    @Test func gl3NurEntfernteVertreterIstDieErsteFreieFassung() async throws {
        world.row("b", order: 1)
        world.row("c", order: 2)
        let gone = world.star("x", at: 100, storedKey: "t:1")
        let reading = try await world.goneListing()
        let entry = try #require(reading.entries.first)
        #expect(reading.entries.count == 1)
        #expect(entry.representative == .stream("b") && !entry.representativeIsMember)
        #expect(entry.memberIDs == [gone.id] && entry.origins[.stream] == .stream("b"))
        #expect(reading.channels.map(\.streamID) == ["b"], "die Karte des Vertreters liegt in der Lesung")
        #expect(entry.identity == world.identity("t:1"))
    }

    /// GL4/GL6: Keine freie, gelistete Fassung (nur in einer ausgeblendeten Kategorie): kein Eintrag (L-35, L-30).
    @Test func gl4gl6OhneFreieFassungKeinEintrag() async throws {
        world.row("b", group: "Versteckt", order: 1)
        world.hide("Versteckt")
        world.star("x", at: 100, storedKey: "t:1")
        let reading = try await world.goneListing()
        #expect(reading.entries.isEmpty && reading.channels.isEmpty)
    }

    /// GL5 (L-28): Unter greifender Sperre liest der Gone-Teil nie: kein Schritt, keine entfernte Fassung zählt.
    @Test func gl5UnterSperreKeinGoneTeil() async throws {
        world.row("b", group: "Frei", order: 1)
        world.row("c", group: "Gesperrt", order: 2)
        world.star("x", at: 100, storedKey: "t:1")
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(locks: world.locked(["Gesperrt"]), goneProbe: world.stepLog(log))
        #expect(reading.entries.isEmpty && log.all.isEmpty)
        let open = try await world.goneListing()
        #expect(open.entries.count == 1, "ohne Sperre zählt sie: Kontrolle")
    }

    /// Eine vorhandene, aber gesperrte oder ausgeblendete Zeile ist nicht entfernt (L-29, L-30): Sie bleibt, was sie heute ist.
    @Test func vorhandeneGesperrteZeileIstNichtEntfernt() async throws {
        world.row("g", group: "Gesperrt", order: 1)
        world.row("b", group: "Frei", order: 2)
        world.star("g", at: 100, storedKey: "t:1")
        let reading = try await world.goneListing(locks: world.locked(["Gesperrt"]))
        #expect(reading.entries.isEmpty, "die gesperrte Fassung zeigt nichts, und sie gilt nicht als entfernt")
    }

    // MARK: - GL7: Vertrag gegen die Regel auf der Detailseite

    /// GL7: `memberIDs` ist die Menge, die `members(rows:deck:gone:)` über das Deck des Ursprungs ergibt (eine Regel).
    @Test func gl7MitgliederGleichenDerRegelAufDemDeck() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.row("c", key: "t:2", order: 3)
        world.star("a", at: 300)
        world.star("x", at: 200, storedKey: "t:1")
        world.star("y", at: 100, storedKey: "t:2")
        world.star("z", at: 50, storedKey: "t:3")
        let reading = try await world.goneListing()
        #expect(reading.entries.count == 2, "t:3 hat keine freie Fassung")
        for entry in reading.entries {
            guard case .stream(let origin)? = entry.origins[.stream] else { Issue.record("Ursprung fehlt"); continue }
            let ruleMembers = try await memberIDs(origin: origin)
            #expect(Set(entry.memberIDs) == ruleMembers, "Eintrag \(entry.identity?.titleKey ?? "?")")
        }
    }

    /// Die Mitglieder nach der Regel der Detailseite: `members(rows:deck:gone:)` über das Deck und die entfernten Anker.
    private func ruleMembers(_ deck: TitleFavoriteDeck?) async throws -> Set<UUID> {
        guard let deck else { return [] }
        let repository = world.repository
        let gone = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleFavoriteGone(deck: deck, locks: .off, userEnabled: true)
        }
        let rows = try world.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
        return Set(TitleFavoriteMembership.members(rows: rows, deck: deck, gone: gone).map(\.id))
    }

    private func streamDeck(_ streamID: String, kind: ChannelKind) async throws -> TitleFavoriteDeck? {
        let (repository, source) = (world.repository, world.source)
        let entry: TitleEntryRef = kind == .series ? .series(sourceID: source, streamID: streamID) : .film(sourceID: source, streamID: streamID)
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(entry: entry, locks: .off, userEnabled: true)
        }
        return result.deck.map(TitleFavoriteDeck.stream)
    }

    private func directoryDeck(_ origin: FavoriteAnchor?, titleKey: String) async throws -> TitleFavoriteDeck? {
        guard case .series(let seriesKey, let group)? = origin else { return nil }
        let (repository, source) = (world.repository, world.source)
        let ref = SeriesDirectoryRef(sourceID: source, groupTitle: group, seriesKey: seriesKey)
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.seriesDirectoryDeck(entry: ref, titleKey: titleKey, locks: .off, userEnabled: true)
        }
        return result.deck.map(TitleFavoriteDeck.directory)
    }

    private func memberIDs(origin: String) async throws -> Set<UUID> {
        try await ruleMembers(streamDeck(origin, kind: .vod))
    }

    /// GL7 (M3U nur entfernt): Der Ursprung ist die erste Verzeichniszeile; die Mitglieder gleichen der Regel auf dem Verzeichnis-Deck.
    /// Eine entfernte Zeile ohne gespeicherte oder mit fremder Kennung zählt in keiner der beiden.
    @Test func gl7M3UNurEntferntMitgliederGleichenDerRegel() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:9", order: 1)
        let gone = world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        world.star("", kind: .series, at: 90, seriesKey: "dy", group: "G")
        world.star("", kind: .series, at: 80, storedKey: "t:fremd", seriesKey: "dz", group: "G")
        let reading = try await world.goneListing(kind: .series)
        let entry = try #require(reading.entries.first { $0.identity == world.identity("t:9", kind: .series) })
        #expect(entry.memberIDs == [gone.id])
        let rule = try await ruleMembers(directoryDeck(entry.origins[.directory], titleKey: "t:9"))
        #expect(rule == [gone.id] && Set(entry.memberIDs) == rule)
    }

    /// GL7 (verschmolzene Serie): gezeigte M3U-Zeile plus entfernte Xtream-Zeile desselben Titels; die Mitglieder sind die Vereinigung
    /// der Regel über beide Decks (Stream-Deck vom Stream-Ursprung, Verzeichnis-Deck vom Verzeichnis-Ursprung).
    @Test func gl7VerschmolzeneSerieMitgliederGleichenDerVereinigungBeiderDecks() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:7", order: 1)
        world.row("y", name: "Testserie", key: "t:7", kind: .series, order: 1)
        let shown = world.star("", kind: .series, at: 200, seriesKey: "d1", group: "G")
        let gone = world.star("x", kind: .series, at: 100, storedKey: "t:7")
        let reading = try await world.goneListing(kind: .series)
        let entry = try #require(reading.entries.first { $0.identity == world.identity("t:7", kind: .series) })
        #expect(reading.entries.count == 1 && Set(entry.memberIDs) == [shown.id, gone.id])
        let stream = try await ruleMembers(streamDeck("y", kind: .series))
        let directory = try await ruleMembers(directoryDeck(entry.origins[.directory], titleKey: "t:7"))
        #expect(stream == [gone.id] && directory == [shown.id])
        #expect(entry.origins[.stream] == .stream("y"), "die entfernte Stream-Zeile hängt am Stream-Ursprung, nicht am Verzeichnis")
        #expect(Set(entry.memberIDs) == stream.union(directory))
    }

    // MARK: - GL9: gebündelt, nie je Titel

    /// GL9: 120 entfernte Zeilen mit 120 Kennungen: Auflösung der Anker in Blöcken zu 50 (drei), je Kennung genau eine **tatsächliche**
    /// indizierte Abfrage (die Zählnaht sitzt am Abruf in `TitleVersionLookup`) und eine Auflösung, **kein** Deck-Leser je Titel.
    @Test func gl9GebuendeltInBloeckenNieJeTitel() async throws {
        for index in 0..<120 {
            world.row("v\(index)", key: "t:\(index)", order: index)
            world.star("x\(index)", at: TimeInterval(1_000 + index), storedKey: "t:\(index)")
        }
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(goneProbe: world.stepLog(log))
        #expect(reading.entries.count == 120)
        #expect(count(log, "streamBlock") == 3, "120 Kandidaten in Blöcken zu 50")
        #expect(count(log, "versionKey") == 120, "je Kennung eine Abfrage, kein IN über alle")
        #expect(count(log, "anchorResolve") == 120, "je Kennung eine Auflösung: die erste Fassung trägt")
        #expect(count(log, "stamp") == 0 && count(log, "favoriteRows") == 0, "nichts je Titel: kein Deck-Leser")
    }

    // MARK: - GL11: M3U

    /// GL11: Ein M3U-Titel nur über eine entfernte Verzeichnis-Fassung: Vertreter ist die erste Zeile der Verzeichnisse.
    @Test func gl11M3UNurEntfernteVertreterIstDieErsteVerzeichniszeile() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:9", order: 1)
        world.dir("d2", group: "G", key: "t:9", order: 2)
        let gone = world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        let reading = try await world.goneListing(kind: .series)
        let entry = try #require(reading.entries.first)
        #expect(reading.entries.count == 1)
        #expect(entry.representative == .series(seriesKey: "d1", groupTitle: "G") && !entry.representativeIsMember)
        #expect(entry.memberIDs == [gone.id] && entry.origins[.directory] == .series(seriesKey: "d1", groupTitle: "G"))
        #expect(reading.series.map(\.seriesKey) == ["d1"])
    }

    // GL8 und GL8b (zwei Klammern mit abweichender Marke oder Generation) entfallen mit der zweiten Verzeichnis-Klammer
    // (Plan §30.r.2.2 Regel 3, §30.r.11.1): GL8' (Marke stammt aus der einen Klammer) und GV1 (Marker wechselt: eine Generation,
    // eine Wiederholung) stehen in `TitleFavoriteGroupTests`.

    // MARK: - GL12: Abruffehler

    /// GL12: Scheitert der Gone-Teil, gilt die Lesung ohne ihn (nur der eigene Stand), nicht ein Fehler der ganzen Lesung.
    @Test func gl12FehlerImGoneTeilLesungOhneIhn() async throws {
        world.row("a", order: 1)
        world.row("b", key: "t:2", order: 2)
        world.star("a", at: 200)
        world.star("y", at: 100, storedKey: "t:2")
        let withGone = try await world.goneListing()
        #expect(withGone.entries.count == 2)
        let failing = try await world.goneListing(goneProbe: TitleFavoriteGoneRead.Probe(failOn: .streamBlock))
        let without = try await world.goneListing(includeGone: false)
        #expect(failing == without, "ein Fehler im Gone-Teil lässt genau die Lesung ohne ihn")
    }

    /// GL12 (M3U): Dasselbe für den Verzeichnis-Teil: ein Lesefehler lässt die Lesung ohne ihn, er wirft nicht.
    @Test func gl12FehlerImVerzeichnisTeilLesungOhneIhn() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:9", order: 1)
        world.star("", kind: .series, at: 200, seriesKey: "d1", group: "G")
        world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        #expect(try await world.goneListing(kind: .series).entries[0].memberIDs.count == 2)
        let failing = try await world.goneListing(kind: .series, goneProbe: TitleFavoriteGoneRead.Probe(failOn: .directoryLookup))
        #expect(failing == (try await world.goneListing(kind: .series, includeGone: false)))
    }
}

/// GL9b, GL3c, GL3d, GL2b: Vertreterbedarf, Reihenfolge und Rückkehr einer Fassung (getrennt, damit der Typ klein bleibt).
@MainActor
extension TitleFavoriteGoneListingReadTests {
    /// GL9b' (Plan §30.q.1 Punkt 4, §30.r.11.1): Je Titel nur bis zur ersten freien Fassung. Die erste Fassung ist uneindeutig (dieselbe
    /// Stream-Kennung in zwei Titeln), die zweite trägt: zwei Runden mit je einer Auflösung, die dritte wird nie aufgelöst.
    @Test func gl9bNurBisZurErstenFreienFassungAufloesen() async throws {
        world.row("c1", key: "t:A", order: 1)
        world.row("c1", group: "G2", key: "t:Z", order: 2)
        world.row("a2", key: "t:A", order: 3)
        world.row("a3", key: "t:A", order: 4)
        world.star("x", at: 100, storedKey: "t:A")
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(goneProbe: world.stepLog(log))
        #expect(reading.entries.first?.representative == .stream("a2"))
        #expect(count(log, "anchorResolve") == 2)
        #expect(count(log, "anchorRound") == 2, "höchstens zwei Runden")
    }

    /// GL3c: Einen Vertreter liest nur ein Titel „nur entfernt“. Ein Titel mit gezeigtem Mitglied der Form (t:1) braucht keinen.
    @Test func gl3cVertreterNurFuerTitelOhneGezeigtesMitglied() async throws {
        world.row("a", key: "t:1", order: 1)
        world.row("b", key: "t:2", order: 2)
        world.star("a", at: 300)
        world.star("x", at: 200, storedKey: "t:1")
        world.star("y", at: 100, storedKey: "t:2")
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(goneProbe: world.stepLog(log))
        #expect(reading.entries.count == 2)
        #expect(count(log, "versionKey") == 1 && count(log, "anchorResolve") == 1, "nur t:2")
        #expect(reading.channels.map(\.streamID) == ["a", "b"])
    }

    /// GL3d: Die Vertreter stehen in der Reihenfolge der Kandidaten, nicht in der des Wörterbuchs.
    @Test func gl3dVertreterInFesterReihenfolge() async throws {
        let ids = (0..<8).map { "v\($0)" }
        for (index, id) in ids.enumerated() {
            world.row(id, key: "t:\(index)", order: index)
            world.star("x\(index)", at: TimeInterval(1_000 - index), storedKey: "t:\(index)")
        }
        let first = try await world.goneListing().channels.map(\.streamID)
        #expect(first == ids)
    }

    /// GL2b (Plan): Eine entfernte Fassung kehrt in den Katalog zurück: Die Zeile ist ein gezeigtes Mitglied, nicht zugleich entfernt.
    @Test func gl2bFassungKehrtZurueck() async throws {
        world.row("b", order: 1)
        let star = world.star("x", at: 100, storedKey: "t:1")
        let before = try #require(try await world.goneListing().entries.first)
        #expect(before.representative == .stream("b") && !before.representativeIsMember && before.memberIDs == [star.id])
        world.row("x", order: 2)
        let after = try await world.goneListing()
        let entry = try #require(after.entries.first)
        #expect(after.entries.count == 1 && entry.representative == .stream("x") && entry.representativeIsMember)
        #expect(entry.memberIDs == [star.id], "einmal gezählt, nicht zusätzlich als entfernt")
        #expect(after.channels.map(\.streamID) == ["x"])
    }
}

// MARK: - GL13 und Gleichheit des gebündelten Deck-Lesers

/// Der gebündelte Deck-Leser (`TitleVersionLookup.versionRows(titleKeys:)`) liefert je Kennung feste Erwartungen, und
/// `firstFreeVersions` gleicht `readDeck(…).versions.first` (Vertrag GL13) für die ganze Matrix.
@MainActor
struct TitleVersionBundleContractTests {
    fileprivate let world: TitleListWorld

    init() throws {
        world = try TitleListWorld()
        // t:A: erste Zeile ausgeblendet, zweite frei; t:B: erste gesperrt; t:C: uneindeutig; t:D: 30 Fassungen (Deckel 24); t:E: nur ausgeblendet.
        world.row("a1", group: "H", key: "t:A", order: 1)
        world.row("a2", group: "G", key: "t:A", order: 2)
        world.row("b1", group: "L", key: "t:B", order: 3)
        world.row("b2", group: "G", key: "t:B", order: 4)
        world.row("c1", group: "G", key: "t:C", order: 5)
        world.row("c1", group: "G2", key: "t:Z", order: 6)
        for index in 0..<30 { world.row("d\(index)", group: "G", key: "t:D", order: 10 + index) }
        world.row("e1", group: "H", key: "t:E", order: 50)
        world.hide("H")
    }

    private let keys = ["t:A", "t:B", "t:C", "t:D", "t:E", "t:fehlt"]

    /// Das Bündel liefert je Kennung die festen Erwartungen (nicht den Einzelaufruf, der selbst das Bündel ruft): Ausblendung,
    /// Sperre, Deckel 24 in Playlist-Reihenfolge, leere und fehlende Kennungen.
    @Test func buendelLiefertJeKennungDieErwartetenFassungen() throws {
        try world.save()
        let context = ModelContext(world.container)
        let read = LockedRead(sourceID: world.source, kind: .vod, locks: world.locked(["L"]))
        try read.run(in: context) { generation, filter in
            let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: world.source, kind: .vod, context: context)
            let bundle = try TitleVersionLookup.versionRows(
                in: context, sourceID: world.source, kind: .vod, titleKeys: keys, generation: generation, filter: filter, hiddenKeys: hidden
            )
            #expect(bundle["t:A"]?.map(\.streamID) == ["a2"], "erste Zeile ausgeblendet")
            #expect(bundle["t:B"]?.map(\.streamID) == ["b2"], "erste Zeile gesperrt")
            #expect(bundle["t:C"]?.map(\.streamID) == ["c1"])
            #expect(bundle["t:D"]?.map(\.streamID) == (0..<TitleVersionLookup.versionCap).map { "d\($0)" }, "Deckel, Playlist-Reihenfolge")
            #expect(bundle["t:E"]?.isEmpty == true && bundle["t:fehlt"]?.isEmpty == true)
        }
    }

    /// GL13: `firstFreeVersions` gleicht dem ersten Eintrag des Decks, das `readDeck` für diese Fassung liefert; wo es keine gibt,
    /// liefert `readDeck` für keine Fassung der Kennung ein Deck.
    @Test(arguments: [false, true]) func gl13ErsteFreieFassungGleichtReadDeck(locked: Bool) async throws {
        try world.save()
        let locks = locked ? world.locked(["L"]) : ContentLockSnapshot.off
        let context = ModelContext(world.container)
        let read = LockedRead(sourceID: world.source, kind: .vod, locks: locks)
        let first = try read.run(in: context) { generation, filter in
            let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: world.source, kind: .vod, context: context)
            return try TitleFavoriteGoneRead.firstFreeVersions(
                keys: keys, scope: .init(sourceID: world.source, kind: .vod, activeGeneration: generation),
                filter: filter, hiddenKeys: hidden, in: context
            )
        }
        let repository = world.repository
        let source = world.source
        for key in keys {
            let all = try context.fetch(FetchDescriptor<CachedChannel>()).filter { $0.titleKey == key }.map(\.streamID)
            if let expected = first[key] {
                let deck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                    try await repository.titleVersionDeck(entry: .film(sourceID: source, streamID: expected.streamID), locks: locks, userEnabled: true)
                }
                #expect(deck.deck?.versions.first?.streamID == expected.streamID, "Kennung \(key)")
            } else {
                for streamID in Set(all) {
                    let deck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                        try await repository.titleVersionDeck(entry: .film(sourceID: source, streamID: streamID), locks: locks, userEnabled: true)
                    }
                    #expect(deck.deck == nil, "Kennung \(key): kein Deck für \(streamID), also auch keine erste freie Fassung")
                }
            }
        }
        #expect(first["t:A"]?.streamID == "a2" && first["t:D"]?.streamID == "d0")
        #expect(first["t:C"] == nil && first["t:E"] == nil && first["t:fehlt"] == nil)
        #expect(first["t:B"]?.streamID == (locked ? "b2" : "b1"))
    }
}
#endif
