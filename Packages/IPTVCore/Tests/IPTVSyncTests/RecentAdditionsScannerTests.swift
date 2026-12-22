import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Gemeinsamer Aufbau beider Scanner-Suiten — eine Stelle, damit die zwei Suiten unten nicht
/// zwei leicht verschiedene Testwelten aufbauen.
@MainActor
private struct ScannerBed {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    func insertSource(_ container: ModelContainer, id: UUID, kind: SourceKind) throws {
        let context = container.mainContext
        let source = Source(kind: kind, displayName: "Test")
        source.id = id
        context.insert(source)
        try context.save()
    }

    @discardableResult
    func insertChannel(
        _ container: ModelContainer, streamID: String, name: String? = nil,
        kind: ChannelKind = .vod, sourceID: UUID, group: String? = "Filme",
        addedDaysAgo: Double? = nil, firstSeenDaysAgo: Double? = nil,
        importOrder: Int = 0, generation: UUID? = nil
    ) throws -> CachedChannel {
        let context = container.mainContext
        let channel = CachedChannel(
            streamID: streamID, name: name ?? streamID, groupTitle: group, kind: kind,
            sourceID: sourceID, generation: generation
        )
        channel.providerAddedAt = addedDaysAgo.map { now.addingTimeInterval(-$0 * 24 * 3600) }
        channel.firstSeenAt = firstSeenDaysAgo.map { now.addingTimeInterval(-$0 * 24 * 3600) }
        channel.importOrder = importOrder
        context.insert(channel)
        try context.save()
        return channel
    }

    func insertSeries(
        _ container: ModelContainer, seriesKey: String, title: String? = nil, sourceID: UUID,
        group: String? = "Serien", seenDaysAgo: Double? = nil, importOrder: Int = 0
    ) throws {
        let context = container.mainContext
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: seriesKey,
            displayTitle: title ?? seriesKey, importOrder: importOrder,
            firstSeenAt: seenDaysAgo.map { now.addingTimeInterval(-$0 * 24 * 3600) }
        ))
        try context.save()
    }

    func movieIDs(_ additions: RecentCatalogAdditions) -> [String] {
        guard case let .movies(rows) = additions else {
            Issue.record("Erwartete Filme, bekam \(additions)")
            return []
        }
        return rows.map(\.streamID)
    }
}

/// B-782 — Die Reihenfolge des Neuzugangs-Scans: „neueste zuerst", undatierte hinten, und die
/// Gleichstands-Richtung, die am Quellentyp hängt.
@Suite("RecentAdditionsScanner · Reihenfolge")
@MainActor
struct RecentAdditionsScannerOrderTests {
    private let bed = ScannerBed()
    // MARK: - Reihenfolge

    /// Bei Xtream entscheidet das Anbieterdatum, und zwar absteigend: der zuletzt eingestellte
    /// Titel steht vorn.
    @Test func xtreamOrdnetNachAnbieterdatumNeuesteZuerst() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "alt", sourceID: sourceID, addedDaysAgo: 100)
        try bed.insertChannel(container, streamID: "neu", sourceID: sourceID, addedDaysAgo: 1)
        try bed.insertChannel(container, streamID: "mittel", sourceID: sourceID, addedDaysAgo: 10)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["neu", "mittel", "alt"])
    }

    /// Titel ohne Datum stehen HINTER jedem datierten — das ist keine Zufälligkeit der Datenbank,
    /// sondern die Regel: „kein Datum" heißt „schon da gewesen", nicht „unbekannt neu".
    @Test func undatierteStehenHinterJedemDatum() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "ohne", sourceID: sourceID, importOrder: 0)
        try bed.insertChannel(container, streamID: "uralt", sourceID: sourceID, addedDaysAgo: 3_000, importOrder: 1)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["uralt", "ohne"])
    }

    /// **Die Datumsgrenze des Scans:** Ein Datum weit in der Zukunft kann nur von einer kaputten
    /// Panel-Uhr stammen. Es darf die Zeile nicht an die Spitze heben — sie fällt ans Ende, wie
    /// jede undatierte Zeile.
    @Test func kaputtesZukunftsdatumSortiertNichtNachVorn() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "zukunft", sourceID: sourceID, addedDaysAgo: -30, importOrder: 0)
        try bed.insertChannel(container, streamID: "echt", sourceID: sourceID, addedDaysAgo: 5, importOrder: 1)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["echt", "zukunft"])
    }

    /// Bei M3U gibt es kein Anbieterdatum; dort trägt der eigene Beobachtungszeitpunkt
    /// (`firstSeenAt`) — dieselbe geteilte Regel wie am Modell (`newBadgeDate`).
    @Test func m3uNutztDenEigenenBeobachtungszeitpunkt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertChannel(container, streamID: "alt", sourceID: sourceID, firstSeenDaysAgo: 40)
        try bed.insertChannel(container, streamID: "neu", sourceID: sourceID, firstSeenDaysAgo: 2)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["neu", "alt"])
    }

    /// **Die Gleichstands-Richtung hängt am Quellentyp** (B-708/B-640). Ohne Datum gilt bei einer
    /// M3U-Playlist „neue Einträge stehen vorn": Position 0 zuerst.
    @Test func m3uOhneDatumLiestDiePlaylistVonVorn() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertChannel(container, streamID: "spaet", sourceID: sourceID, importOrder: 9)
        try bed.insertChannel(container, streamID: "frueh", sourceID: sourceID, importOrder: 0)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["frueh", "spaet"])
    }

    /// Bei Xtream läuft die Position gemeinsam mit dem Datum absteigend — ein später eingetragener
    /// Titel ist der neuere. Die entgegengesetzte Richtung zur M3U-Regel darüber ist Absicht.
    @Test func xtreamOhneDatumLiestDiePositionVonHinten() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "spaet", sourceID: sourceID, importOrder: 9)
        try bed.insertChannel(container, streamID: "frueh", sourceID: sourceID, importOrder: 0)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["spaet", "frueh"])
    }

    /// **B-712:** Ungestempelte M3U-Serien lesen auf der Startseiten-Reihe
    /// dieselbe Positionsrichtung wie der Katalog — vom Fuß, nicht vom Kopf. Sonst laufen
    /// `discoverRail` und „Neueste zuerst" im Serienkatalog auseinander.
    @Test func m3uSerienOhneStempelLesenVomFussWieDerKatalog() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertSeries(container, seriesKey: "arcane", title: "Arcane", sourceID: sourceID, importOrder: 0)
        try bed.insertSeries(container, seriesKey: "bigmouth", title: "Big Mouth", sourceID: sourceID, importOrder: 1)
        try bed.insertSeries(container, seriesKey: "thunder3", title: "Thunder 3", sourceID: sourceID, importOrder: 2)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .series, sourceID: sourceID, now: bed.now)

        guard case let .m3uSeries(rows) = result else {
            Issue.record("Erwartete .m3uSeries, bekam \(result)")
            return
        }
        #expect(rows.map(\.seriesKey) == ["thunder3", "bigmouth", "arcane"])
        #expect(rows.allSatisfy { $0.firstSeenAt == nil })
    }
}

/// B-782 — Wogegen der Scan liest: sichtbare Generation, Anbieter-Ausblendung, Promo-Filter,
/// Xtream/M3U-Verzweigung und die beiden Deckel.
@Suite("RecentAdditionsScanner · Ausschnitt und Deckel")
@MainActor
struct RecentAdditionsScannerScopeTests {
    private let bed = ScannerBed()

    // MARK: - Sichtbarkeit und Generation

    /// Vom ANBIETER ausgeblendete Kategorien (`##`) und Promo-Platzhalter (`####`) kommen gar nicht
    /// erst als Kandidaten in Frage — dieselbe Regel wie im Trend-Abgleich.
    @Test func promoUndAnbieterAusblendungFallenRaus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "ok", sourceID: sourceID, addedDaysAgo: 5)
        try bed.insertChannel(
            container, streamID: "promo", name: "#### WERBUNG ####", sourceID: sourceID, addedDaysAgo: 1
        )
        try bed.insertChannel(
            container, streamID: "versteckt", sourceID: sourceID, group: "## INTERN", addedDaysAgo: 1
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["ok"])
    }

    /// Nur die sichtbare Generation zählt. Reste eines abgebrochenen Import-Laufs dürfen nicht als
    /// „Neuzugang" an den Anfang des Bildschirms geraten.
    @Test func nurDieSichtbareGenerationZaehlt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let sichtbar = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(
            container, streamID: "abfall", sourceID: sourceID, addedDaysAgo: 1, generation: UUID()
        )
        try bed.insertChannel(
            container, streamID: "gueltig", sourceID: sourceID, addedDaysAgo: 50, generation: sichtbar
        )
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: bed.now)
        meta.setActiveChannelGeneration(sichtbar, for: .vod)
        context.insert(meta)
        try context.save()

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == ["gueltig"])
    }

    /// **Scan und Materialisierung lesen DIESELBE Generation**.
    ///
    /// Dieselbe Stream-Identität liegt in zwei Generationen mit verschiedenen Daten. Die
    /// zurückgegebene Zeile muss die der SICHTBAREN Generation sein — käme sie aus der anderen,
    /// stammte die Reihenfolge aus dem einen und der Inhalt aus dem anderen Bestand.
    ///
    /// **Was dieser Test NICHT kann:** einen Generationswechsel exakt zwischen Bestenliste und
    /// Materialisierung erzwingen. Genau dieses Fenster gibt es nach dem Umbau nicht mehr — beide
    /// Hälften liegen in einer einzigen `readConsistently`-Klammer. Dass diese Klammer einen
    /// Wechsel MITTEN im Lesen erkennt und den ganzen Vorgang wiederholt, prüft
    /// `ChannelFetchReadPolicyTests` unten mit einer geskripteten Marker-Folge; der Test hier
    /// sichert die andere Hälfte der Zusage — dass die Materialisierung überhaupt an die
    /// Generation gebunden ist.
    @Test func materialisierungLiestDieGenerationDesScans() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let sichtbar = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(
            container, streamID: "gleich", name: "Alte Fassung", sourceID: sourceID,
            addedDaysAgo: 300, generation: UUID()
        )
        try bed.insertChannel(
            container, streamID: "gleich", name: "Neue Fassung", sourceID: sourceID,
            addedDaysAgo: 2, generation: sichtbar
        )
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: bed.now)
        meta.setActiveChannelGeneration(sichtbar, for: .vod)
        context.insert(meta)
        try context.save()

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        guard case let .movies(rows) = result else {
            Issue.record("Erwartete Filme, bekam \(result)")
            return
        }
        #expect(rows.map(\.name) == ["Neue Fassung"])
    }

    /// Die Materialisierung gibt die Rangfolge der Bestenliste zurück, nicht die Reihenfolge der
    /// Datenbank („Tests Required"). Der Lookup sichert Sichtbarkeit und
    /// Generation zu — die ORDNUNG stellt der Scanner selbst wieder her, und das muss auch bei
    /// mehr als einer Handvoll Zeilen halten.
    @Test func dieMaterialisierungBehaeltDieRangfolgeBei() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        // Scan-Reihenfolge ist `streamID` aufsteigend (m00 … m11), die Datumsordnung ist exakt
        // umgekehrt. Wer die Rangfolge verliert, bekommt hier sichtbar die falsche Liste.
        for index in 0..<12 {
            try bed.insertChannel(
                container, streamID: String(format: "m%02d", index), sourceID: sourceID,
                addedDaysAgo: Double(12 - index)
            )
        }

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(bed.movieIDs(result) == (0..<12).reversed().map { String(format: "m%02d", $0) })
    }

    /// **Der Scan liefert BEIDE Gruppen einer doppelt geführten Adresse** —
    /// und reduziert bewusst nicht auf eine. Welche Fassung am Ende einen Kopfplatz bekommt,
    /// entscheidet erst die Auswahl, nachdem sie den Nutzerfilter angewandt hat; sonst risse eine
    /// ausgeblendete Gewinnerzeile ihre sichtbare Zweitfassung mit.
    @Test func beideGruppenEinerAdresseKommenZurueck() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertChannel(
            container, streamID: "doppelt", sourceID: sourceID, group: "Action", firstSeenDaysAgo: 2
        )
        try bed.insertChannel(
            container, streamID: "doppelt", sourceID: sourceID, group: "Neu", firstSeenDaysAgo: 4
        )
        try bed.insertChannel(
            container, streamID: "einzeln", sourceID: sourceID, group: "Action", firstSeenDaysAgo: 5
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        guard case let .movies(rows) = result else {
            Issue.record("Erwartete Filme, bekam \(result)")
            return
        }
        #expect(rows.map(\.streamID) == ["doppelt", "doppelt", "einzeln"])
        #expect(rows.map(\.groupTitle) == ["Action", "Neu", "Action"])
    }

    /// **Die gruppengenaue Materialisierung**: Jede zurückgegebene Zeile trägt
    /// die Gruppe UND den Namen, die zu ihrem Rangplatz gehören — nicht die irgendeiner anderen
    /// Zeile mit derselben Adresse. Ohne diese Bindung entschiede die nicht zugesicherte
    /// Datenbankreihenfolge, welche Fassung der Nutzer sieht.
    @Test func beiZweiGruppenKommtDieGewinnerzeileZurueck() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        // Die Verlierer-Zeile wird ZUERST eingefügt: Käme die Datenbankreihenfolge zum Tragen,
        // stünde sie vorn und der Test schlüge fehl.
        try bed.insertChannel(
            container, streamID: "doppelt", name: "Film (Neu-Fassung)", sourceID: sourceID,
            group: "Neu", firstSeenDaysAgo: 20, importOrder: 9
        )
        try bed.insertChannel(
            container, streamID: "doppelt", name: "Film (Action-Fassung)", sourceID: sourceID,
            group: "Action", firstSeenDaysAgo: 2, importOrder: 0
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        guard case let .movies(rows) = result else {
            Issue.record("Erwartete Filme, bekam \(result)")
            return
        }
        // Die jüngere Action-Fassung führt; ihre Gruppe und ihr Name reisen paargenau mit.
        #expect(rows.map(\.groupTitle) == ["Action", "Neu"])
        #expect(rows.map(\.name) == ["Film (Action-Fassung)", "Film (Neu-Fassung)"])
    }

    /// Auch bei Gleichstand im Datum darf nicht die Datenbank entscheiden: Dann trägt die
    /// Playlist-Position, und bei M3U steht „vorn" für „neu".
    @Test func beiGleichemDatumEntscheidetDiePlaylistPosition() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertChannel(
            container, streamID: "doppelt", name: "Film (hinten)", sourceID: sourceID,
            group: "Hinten", firstSeenDaysAgo: 3, importOrder: 77
        )
        try bed.insertChannel(
            container, streamID: "doppelt", name: "Film (vorn)", sourceID: sourceID,
            group: "Vorn", firstSeenDaysAgo: 3, importOrder: 1
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        guard case let .movies(rows) = result else {
            Issue.record("Erwartete Filme, bekam \(result)")
            return
        }
        #expect(rows.map(\.groupTitle) == ["Vorn", "Hinten"])
        #expect(rows.map(\.name) == ["Film (vorn)", "Film (hinten)"])
    }

    // MARK: - Verzweigung Xtream / M3U

    /// Eine Xtream-`.series`-Zeile IST die Serie und kommt als Kanal-Schnappschuss zurück.
    @Test func xtreamSerienKommenAlsKanalzeilen() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(
            container, streamID: "s1", kind: .series, sourceID: sourceID, group: "Serien", addedDaysAgo: 3
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .series, sourceID: sourceID, now: bed.now)

        guard case let .xtreamSeries(rows) = result else {
            Issue.record("Erwartete .xtreamSeries, bekam \(result)")
            return
        }
        #expect(rows.map(\.streamID) == ["s1"])
    }

    /// M3U-Serien kommen aus dem Verzeichnis, nicht aus den Episoden-Kanalzeilen.
    @Test func m3uSerienKommenAusDemVerzeichnis() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertSeries(container, seriesKey: "alt", sourceID: sourceID, seenDaysAgo: 200)
        try bed.insertSeries(container, seriesKey: "neu", sourceID: sourceID, seenDaysAgo: 2)
        try bed.insertSeries(
            container, seriesKey: "versteckt", sourceID: sourceID, group: "## INTERN", seenDaysAgo: 1
        )

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .series, sourceID: sourceID, now: bed.now)

        guard case let .m3uSeries(rows) = result else {
            Issue.record("Erwartete .m3uSeries, bekam \(result)")
            return
        }
        #expect(rows.map(\.seriesKey) == ["neu", "alt"])
        #expect(rows.first?.firstSeenAt != nil)
    }

    /// Live hat keinen Kopf und liefert deshalb nichts — ausdrücklich, statt zufällig die
    /// Filmliste zu treffen.
    @Test func liveHatKeinenKopf() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "l1", kind: .live, sourceID: sourceID, addedDaysAgo: 1)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(kind: .live, sourceID: sourceID, now: bed.now)

        #expect(result.isEmpty)
    }

    // MARK: - Deckel

    /// Der Kandidaten-Deckel trunkiert sichtbar — und er nimmt die BESTEN, nicht die ersten der
    /// Scan-Reihenfolge. Genau das ist der Grund für die Bestenliste im Vorbeigehen.
    @Test func deckelNimmtDieNeuestenNichtDieErstgescannten() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        // Scan-Reihenfolge ist `streamID` aufsteigend: a, b, c, d. Die Datumsordnung ist umgekehrt.
        for (index, id) in ["a", "b", "c", "d"].enumerated() {
            try bed.insertChannel(
                container, streamID: id, sourceID: sourceID, addedDaysAgo: Double(4 - index)
            )
        }

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(
            kind: .vod, sourceID: sourceID, now: bed.now, limit: 2
        )

        #expect(bed.movieIDs(result) == ["d", "c"])
    }

    @Test func limitNullLiefertNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "a", sourceID: sourceID, addedDaysAgo: 1)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(
            kind: .vod, sourceID: sourceID, now: bed.now, limit: 0
        )

        #expect(result.isEmpty)
    }

    /// Das Not-Ventil `scanCap` trunkiert an der stabilen Scan-Reihenfolge (`streamID`) — bewusst
    /// eine Trunkierung, kein Ergebnis-Mechanismus, und deshalb deterministisch prüfbar.
    @Test func scanCapTrunkiertAnDerStabilenReihenfolge() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "a", sourceID: sourceID, addedDaysAgo: 100)
        try bed.insertChannel(container, streamID: "b", sourceID: sourceID, addedDaysAgo: 1)

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let result = try await scanner.recentAdditions(
            kind: .vod, sourceID: sourceID, now: bed.now, scanCap: 1
        )

        #expect(bed.movieIDs(result) == ["a"])
    }

    /// **Ein Aufruf, ein Scan.** Der Kopf darf den sechsstelligen Bestand nicht mehrfach lesen.
    @Test func einAufrufLoestGenauEinenScanAus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        for index in 0..<20 {
            try bed.insertChannel(
                container, streamID: "m\(index)", sourceID: sourceID, addedDaysAgo: Double(index + 1)
            )
        }

        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        _ = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: bed.now)

        #expect(await scanner.scanCountForTesting == 1)
    }
}

extension RecentAdditionsScannerScopeTests {
    /// Die neuesten zwei sind englisch. Ohne Sprachreserve fällt der ältere deutsche Titel aus
    /// dem Deckel; mit Reserve hängt er dahinter, die Spitze bleibt unverändert.
    @Test func sprachReserveHaengtAeltereDeutschtitelHinterDieSpitze() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(
            container, streamID: "en0", sourceID: sourceID, group: "EN | Filme", addedDaysAgo: 1
        )
        try bed.insertChannel(
            container, streamID: "en1", sourceID: sourceID, group: "EN | Filme", addedDaysAgo: 2
        )
        try bed.insertChannel(
            container, streamID: "de-alt", sourceID: sourceID, group: "DE | Filme", addedDaysAgo: 30
        )

        let code: @Sendable (String?) -> String? = { title in
            guard let title else { return nil }
            if title.hasPrefix("EN") { return "EN" }
            if title.hasPrefix("DE") { return "DE" }
            return nil
        }
        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let ohne = try await scanner.recentAdditions(
            kind: .vod, sourceID: sourceID, now: bed.now, limit: 2
        )
        let mit = try await scanner.recentAdditions(
            kind: .vod, sourceID: sourceID, now: bed.now, limit: 2,
            perLanguageLimit: 2, languageCode: code
        )

        #expect(bed.movieIDs(ohne) == ["en0", "en1"])
        let ids = bed.movieIDs(mit)
        #expect(Array(ids.prefix(2)) == ["en0", "en1"])
        #expect(ids.contains("de-alt"))
    }
}

/// **Die Wiederholungspolitik der Kanal-Lesung, isoliert geprüft**.
///
/// `ChannelFetch` hat dieselbe Politik wie `ProgrammeFetch`, war aber bislang nur über ihre
/// Aufrufer mitgeprüft — die Schwesterfassung hat mit `ProgrammeFetchPolicyTests` eine eigene
/// Suite. Der Neuzugangs-Scan verlässt sich jetzt ausdrücklich darauf, dass die Klammer den
/// **ganzen** Vorgang (Scan UND Materialisierung) schützt; damit gehört sie belegt.
///
/// Zwei Aktoren mitten im Aufruf zu verschränken lässt sich nicht deterministisch erzwingen —
/// ein Test über Zeit wäre die bekannte Flackerquelle. Geprüft wird deshalb die Politik selbst.
@Suite struct ChannelFetchReadPolicyTests {
    /// Wechselt der Marker zwischen „vorher" und „nachher", ist das Ergebnis des ersten Versuchs
    /// verworfen und der zweite gewinnt. Genau das schützt den Kanal-Leseweg des Kopfes davor,
    /// Reihenfolge aus dem einen und Inhalt aus dem anderen Bestand zu mischen.
    @Test func einWechselMittenImLesenWiederholtDenGanzenVorgang() throws {
        let alt = UUID()
        let neu = UUID()
        var markerFolge = [alt, neu]
        var gelesen: [UUID?] = []

        let ergebnis = try ChannelFetch.retryingOnGenerationChange(
            readGeneration: { markerFolge.isEmpty ? neu : markerFolge.removeFirst() },
            read: { generation in
                gelesen.append(generation)
                return generation == neu ? "neuer Stand" : "alter Stand"
            }
        )

        #expect(ergebnis == "neuer Stand")
        #expect(gelesen == [alt, neu], "zwei Lesungen — nach dem stabilen Paar ist Schluss")
    }

    /// Ohne Wechsel bleibt es bei einer einzigen Lesung — die Klammer darf den Scan des Kopfes
    /// nicht ohne Anlass verdoppeln.
    @Test func ohneWechselWirdGenauEinmalGelesen() throws {
        let stabil = UUID()
        var gelesen = 0

        _ = try ChannelFetch.retryingOnGenerationChange(
            readGeneration: { stabil },
            read: { _ in gelesen += 1 }
        )

        #expect(gelesen == 1)
    }

    /// Wer schneller umschaltet, als ein Import laufen kann, bekommt einen Fehler statt eines
    /// ungeprüften Stands. Ein leeres Ergebnis wäre von einer echten Lücke nicht zu unterscheiden.
    @Test func dauerhafterWechselWirftStattEinenUngepruefenStandZuLiefern() throws {
        #expect(throws: ChannelCacheError.self) {
            try ChannelFetch.retryingOnGenerationChange(
                readGeneration: { UUID() },
                read: { _ in "egal" }
            )
        }
    }
}

/// B-782 — Die Datumsregel, die Scan und Auswahl teilen.
@Suite("CatalogRecency")
struct CatalogRecencyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func date(daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * 24 * 3600) }

    @Test("Das Fenster sind 30 Tage und die Grenze schliesst ein")
    func windowIsThirtyDaysInclusive() {
        #expect(CatalogRecency.window == 30 * 24 * 3600)
        #expect(CatalogRecency.isRecent(date(daysAgo: 29.9), now: now))
        #expect(CatalogRecency.isRecent(date(daysAgo: 30), now: now))
        #expect(!CatalogRecency.isRecent(date(daysAgo: 30.1), now: now))
    }

    @Test("Ohne Datum gibt es kein Fenster")
    func noDateMeansNotRecent() {
        #expect(!CatalogRecency.isRecent(nil, now: now))
        #expect(CatalogRecency.effectiveDate(nil, now: now) == nil)
    }

    /// Bis zu einem Tag Uhrabweichung wird toleriert; alles darüber ist ein kaputtes Panel und
    /// zählt als „kein Datum".
    @Test("Ein Tag Zukunft ist toleriert, mehr nicht")
    func oneDayIntoTheFutureIsTolerated() {
        #expect(CatalogRecency.isRecent(date(daysAgo: -1), now: now))
        #expect(CatalogRecency.effectiveDate(date(daysAgo: -1), now: now) != nil)
        #expect(!CatalogRecency.isRecent(date(daysAgo: -1.1), now: now))
        #expect(CatalogRecency.effectiveDate(date(daysAgo: -1.1), now: now) == nil)
    }
}
