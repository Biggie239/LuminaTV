#if DEBUG
import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1b: Raster und Mitgliedschaft, Abbruch an der einen Rückgabestelle, Kartenerzeugung nach Bedarf, Erfassung der
/// Favoriten-Tabelle, Stand bei offener Heilung. Alle Fixtures sind erfunden.
@MainActor
extension TitleListWorld {
    /// Der Fall aus #954: 43 gezeigte Serien (Stream-Form), eine Serie nur über eine entfernte Stream-Fassung (Platz 2) und eine
    /// Serie `S` mit gezeigter Stream-Fassung (neuestes Datum) **und** entfernter Verzeichnis-Fassung (ältestes Datum). `S` steht damit
    /// auf dem letzten Platz (45 von 45), nicht auf dem ersten: Das Datum zählt über beide Formen.
    func seedManyTitles() {
        stampDerivation()
        for index in 0..<43 {
            row("s\(index)", name: "Serie \(index)", key: "t:\(index)", kind: .series, order: index)
            star("s\(index)", kind: .series, at: TimeInterval(10_000 - index * 10))
        }
        row("n1", name: "Nur entfernt", key: "t:N", kind: .series, order: 100)
        star("nx", kind: .series, at: 9_995, storedKey: "t:N")
        row("sx", name: "Beide Formen", key: "t:S", kind: .series, order: 101)
        dir("d1", title: "Beide Formen", group: "G", key: "t:S", order: 1)
        star("sx", kind: .series, at: 20_000)
        star("", kind: .series, at: 1, storedKey: "t:S", seriesKey: "dx", group: "G")
    }
}

private struct StoreFailure: Error {}

@MainActor
struct TitleFavoriteGroupReviewTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    // MARK: - Raster: Karten ändern nie, welche Favoriten zählen

    /// 500 jüngere Verzeichnisfavoriten füllen den Deckel; der ältere, vorhandene Favorit `D` desselben Titels `T` liegt darüber, und ein
    /// entfernter Favorit `X` trägt die Kennung `T`.
    private func seedOverCapDirectory() {
        world.stampDerivation()
        for index in 0..<500 {
            world.dir("m\(index)", title: "Serie \(index)", group: "G", key: "t:\(index)", order: index)
            world.star("", kind: .series, at: TimeInterval(100_000 - index), seriesKey: "m\(index)", group: "G")
        }
        world.dir("dD", title: "Titel T", group: "G", key: "t:T", order: 900)
        world.star("", kind: .series, at: 10, seriesKey: "dD", group: "G")
        world.star("", kind: .series, at: 5, storedKey: "t:T", seriesKey: "dx", group: "G")
    }

    /// Weg 1 (Verzeichnis): Ein Raster-Ref auf `D` ändert weder Einträge noch Datum, Ursprung oder Zähler: `T` bleibt mit `D` als Vertreter.
    /// Rot, wenn die Identitäten der Karten in Faltung und Beweis als „gezeigt“ gelten (dann verschwindet `T`).
    @Test func rasterRefAendertNichtWelcheFavoritenZaehlen() async throws {
        seedOverCapDirectory()
        let ref = SeriesDirectoryRef(sourceID: world.source, groupTitle: "G", seriesKey: "dD")
        let plain = try await world.group(kind: .series, demand: .titles)
        let withCard = try await world.group(
            kind: .series, demand: .titles, cards: TitleListAnchors.CardRequest(streams: [], directories: [ref])
        )
        #expect(plain.count == 501 && plain.gone == .included)
        let entry = try #require(plain.listing.entries.first { $0.identity == world.identity("t:T", kind: .series) })
        #expect(entry.origins[.directory] == .series(seriesKey: "dD", groupTitle: "G") && entry.sortDate == Date(timeIntervalSince1970: 5))
        #expect(withCard.listing.entries == plain.listing.entries && withCard.count == plain.count && withCard.titles == plain.titles)
        #expect(withCard.cardIdentities?.byDirectory[ref] == world.identity("t:T", kind: .series), "die Karte bekommt ihre Kennung trotzdem")
    }

    /// Weg 2 (Stempel): Eine nur für Karten angefragte Form mit ungültigem Stempel nimmt nur diesen Karten die Kennung; Stand, Einträge
    /// und Zähler der Favoriten bleiben. Rot, wenn angefragte Karten die Stempelentscheidung bestimmen (dann ist der Stand `nil`).
    @Test(arguments: [false, true]) func kartenFormMitUngueltigemStempelAendertDenStandNicht(directoryCards: Bool) async throws {
        world.stampDerivation()
        world.row("y", name: "Testserie", key: "t:7", kind: .series, order: 1)
        world.dir("d1", group: "G", key: "t:7", order: 1)
        if directoryCards {
            world.row("c1", key: "t:C", kind: .series, order: 2)
            world.star("c1", kind: .series, at: 100)
        } else {
            world.star("", kind: .series, at: 100, seriesKey: "d1", group: "G")
        }
        let plain = try await world.group(kind: .series, demand: .titles)
        let cards = directoryCards
            ? TitleListAnchors.CardRequest(streams: [], directories: [SeriesDirectoryRef(sourceID: world.source, groupTitle: "G", seriesKey: "d1")])
            : TitleListAnchors.CardRequest(streams: [.stored("y", "t:7")], directories: [])
        if directoryCards { TitleListWorld.setDirectoryStamp(0, container: world.container) } else { try world.setStamp(0, kind: .series) }
        let reading = try await world.group(kind: .series, demand: .titles, cards: cards)
        #expect(plain.stand != nil)
        #expect(reading.stand != nil && reading.gone == .included)
        #expect(reading.listing.entries == plain.listing.entries && reading.count == plain.count)
        #expect(reading.cardIdentities?.byStream.isEmpty == true && reading.cardIdentities?.byDirectory.isEmpty == true)
    }

    // MARK: - Abbruch an der einen Rückgabestelle

    /// Ein Leser der Klammer-Marke, der beim zweiten Aufruf (nach dem Rumpf) den Task abbricht und dieselbe Marke zurückgibt.
    private func cancellingReader() -> ChannelFetch.GenerationReader {
        let generation = world.generation
        let calls = Mutex(0)
        return { _, _ in
            let call = calls.withLock { $0 += 1; return $0 }
            if call == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            return generation
        }
    }

    /// Ein Abbruch **nach** dem Ergebnis des Wegs endet als Abbruch: letzter Marker mit Gone, geschlossenes Tor (ohne Gone), ungebündelter
    /// Rückfall (Betriebsart aus, „alles gesperrt“), und ein konkurrierender Store-Fehler. Rot, wenn die Prüfung an der Rückgabe fehlt.
    @Test(arguments: [0, 1, 2, 3, 4]) func abbruchAnDerRueckgabestelle(path: Int) async throws {
        world.row("a", key: "t:1", order: 1)
        world.row("b", key: "t:2", order: 2)
        world.star("a", at: 200)
        world.star("y", at: 100, storedKey: "t:2")
        var seams = ChannelCacheRepository.FavoriteListingSeams()
        var star = TitleListWorld.star()
        var locks = ContentLockSnapshot.off
        let cancelNow: @Sendable () -> Void = { withUnsafeCurrentTask { $0?.cancel() } }
        switch path {
        case 0: seams.generationReader = cancellingReader()
        case 1:
            seams.generationReader = cancellingReader()
            star = TitleListWorld.star(writeOpen: false)
        case 2:
            seams.afterCapture = cancelNow
            star = TitleStarMode(mode: TitleListWorld.ungrouped, writeGate: TitleListWorld.writeGate(open: true))
        case 3:
            seams.afterCapture = cancelNow
            locks = .lockEverything
        default:
            seams.afterCapture = cancelNow
            seams.fetch = { _ in throw StoreFailure() }
        }
        let world = self.world
        let (finalSeams, finalStar, finalLocks) = (seams, star, locks)
        let task = Task { @MainActor in try await world.group(locks: finalLocks, star: finalStar, seams: finalSeams) }
        do {
            let reading = try await task.value
            Issue.record("Weg \(path): Abbruch ging als Ergebnis durch (\(reading.gone))")
        } catch is CancellationError {
            // erwartet
        } catch {
            Issue.record("Weg \(path): Abbruch wurde von einem anderen Fehler verdrängt: \(error)")
        }
    }

    // MARK: - Karten erst für die gewählten Plätze

    /// Zählt die Karten, die während eines Aufrufs entstehen.
    private func builtCards(_ demand: TitleFavoriteGroupDemand) async throws -> (built: Int, reading: TitleFavoriteGroupReading) {
        let counter = TitleListCounter()
        let reading = try await CardBuildProbe.$current.withValue(
            CardBuildProbe(built: { counter.hit() })
        ) { try await world.group(kind: .series, demand: demand) }
        return (counter.value, reading)
    }

    /// Die Erzeugung selbst gezählt: 0 Karten bei `.count`, `.titles` und `limit: 0`, genau 40 bei `limit: 40`, alle bei `nil`; die
    /// Einträge sind für jeden Bedarf dieselben. Rot, wenn Karten vor der Auswahl der Plätze gebaut werden.
    @Test func kartenWerdenNurFuerDieGewaehltenPlaetzeGebaut() async throws {
        world.seedManyTitles()
        let counted = try await builtCards(.count)
        let wanted = try await builtCards(.titles)
        let none = try await builtCards(.cards(limit: 0))
        let limited = try await builtCards(.cards(limit: 40))
        let all = try await builtCards(.cards(limit: nil))
        #expect(counted.built == 0 && wanted.built == 0 && none.built == 0)
        #expect(limited.built == 40)
        #expect(all.built == 46, "44 gezeigte Karten, der Vertreter von „nur entfernt“ und die Verzeichnis-Fassung")
        #expect(counted.reading.listing.entries == all.reading.listing.entries && none.reading.listing.entries == all.reading.listing.entries)
        #expect(none.reading.listing.channels.isEmpty && none.reading.representatives.isEmpty)
    }

    /// E46 (`.cards`): Scheitert der Verzeichnis-Teil, nachdem der Stream-Vertreter schon bewiesen ist, fallen **Vertreterkarte und
    /// Zeilenbeweis** beide weg: Die Ausgabe gleicht der Lesung ohne Schreib-Tor. Rot, wenn der gelungene Teil bleibt.
    @Test func gruppenfehlerNimmtAuchGelungeneVertreterkarten() async throws {
        world.stampDerivation()
        world.row("n1", name: "Nur entfernt", key: "t:8", kind: .series, order: 1)
        world.star("nx", kind: .series, at: 300, storedKey: "t:8")
        world.dir("d9", group: "G", key: "t:9", order: 1)
        world.star("", kind: .series, at: 200, storedKey: "t:9", seriesKey: "dz", group: "G")
        let control = try await world.group(kind: .series)
        #expect(control.representatives["t:8"] != nil && control.listing.channels.map(\.streamID) == ["n1"], "Kontrolle: der Beweis ist gelungen")
        let baseline = try await world.group(kind: .series, star: TitleListWorld.star(writeOpen: false))
        let failing = try await world.group(kind: .series, goneProbe: TitleFavoriteGoneRead.Probe(failOn: .directoryLookup))
        #expect(failing.gone == .failed(.read))
        #expect(failing.representatives.isEmpty && failing.listing.channels.isEmpty && failing.listing.series.isEmpty)
        #expect(failing.listing == baseline.listing && failing.rowIdentities == baseline.rowIdentities)
    }

    // MARK: - Favoriten einmal erfassen

    /// Weg 1: Die abgeleiteten Schlüssel gleichen den Lesern der Basisleser für Dubletten, Alt-Zeilen (Leergruppe) und Mischzeilen.
    @Test func schluesselAusDerErfassungGleichenDenBasislesern() async throws {
        world.star("a", at: 300)
        world.star("a", at: 250)
        world.star("b", at: 200)
        world.star("", kind: .series, at: 150, seriesKey: "m", group: "")
        world.star("", kind: .series, at: 140, seriesKey: "m", group: nil)
        world.star("c", kind: .series, at: 130, seriesKey: "m2", group: "G")
        world.star("d", kind: .series, at: 120)
        try world.save()
        let repository = world.repository
        let source = world.source
        for kind in [ChannelKind.vod, .series] {
            let rows = try await repository.favoriteListingRows(kind: kind, sourceID: source)
            let derived = ChannelCacheRepository.favoriteKeys(of: rows, kind: kind)
            #expect(derived.streams == (try await repository.orderedFavoriteKeys(kind: kind, sourceIDs: [source])), "\(kind)")
            if kind == .series {
                #expect(derived.series == (try await repository.orderedFavoriteSeriesKeys(sourceIDs: [source])))
                #expect(derived.series.count == 2, "Alt-Zeile und nil-Gruppe sind dieselbe Identität")
            } else {
                #expect(derived.series.isEmpty)
            }
        }
    }

    /// Weg 2: Ändert sich die Favoriten-Tabelle **nach** der Erfassung (ein Favorit kommt hinzu, einer verschwindet), gilt der erfasste
    /// Stand: keine Karte ohne Zeile, keine Zeile ohne Karte. Rot, wenn die Schlüssel erneut aus der Tabelle gelesen werden.
    @Test func tabellenAenderungNachDerErfassungWirdNichtGemischt() async throws {
        world.row("a", key: "t:1", order: 1)
        world.row("b", key: "t:2", order: 2)
        world.row("n", key: "t:3", order: 3)
        world.star("a", at: 200)
        world.star("b", at: 100)
        let control = try await world.group()
        let container = world.container
        let source = world.source
        var seams = ChannelCacheRepository.FavoriteListingSeams()
        seams.afterCapture = {
            let context = ModelContext(container)
            let all = (try? context.fetch(FetchDescriptor<FavoriteChannel>())) ?? []
            all.filter { $0.channelStreamID == "a" }.forEach(context.delete)
            let added = FavoriteChannel(channelStreamID: "n", sourceID: source, kind: .vod)
            added.addedAt = Date(timeIntervalSince1970: 300)
            context.insert(added)
            try? context.save()
        }
        let reading = try await world.group(seams: seams)
        #expect(reading.listing.channels.map(\.streamID) == control.listing.channels.map(\.streamID), "nur die erfassten Favoriten")
        #expect(reading.listing.entries == control.listing.entries)
    }

    // MARK: - Stand bei offener Heilung während des Beweises

    /// Wird die Verzeichnis-Heilung **während** des laufenden Gone-Beweises wieder offen, ist der Stand `nil`, `gone == .notRead`, und die
    /// Lesung gleicht der der Basisleser. Rot, wenn die Heilung nach dem Beweis nicht mehr geprüft wird.
    @Test func heilungWirdWaehrendDesBeweisesOffen() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:9", order: 1)
        world.star("", kind: .series, at: 200, seriesKey: "d1", group: "G")
        world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        let control = try await world.group(kind: .series)
        #expect(control.stand != nil && control.gone == .included)
        let container = world.container
        let probe = TitleFavoriteGoneRead.Probe(read: { step in
            guard step == .directoryLookup else { return }
            let context = ModelContext(container)
            (try? context.fetch(FetchDescriptor<CachedSeriesDerivation>()))?.forEach(context.delete)
            try? context.save()
        })
        let reading = try await world.group(kind: .series, goneProbe: probe)
        let base = try await world.listing(kind: .series, mode: TitleListWorld.ungrouped)
        #expect(reading.stand == nil && reading.gone == .notRead)
        #expect(reading.listing == base)
    }
}
#endif
