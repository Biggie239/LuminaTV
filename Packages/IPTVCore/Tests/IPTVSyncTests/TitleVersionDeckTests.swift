import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4a: der Deck-Leser (`ChannelCacheRepository.titleVersionDeck`), je Zeile des Alphabets der
/// Leseentscheidung (Plan §22.2: L1 bis L11 und L21) und der Vertrag gegen den Resolver (§22.4,
/// Grenzliste 29). Die Zeilen L5 (Katalogstand der Quelle) und L12 bis L20 gehören dem neu geplanten
/// Detailpaket (Plan §24).
@MainActor
@Suite struct TitleVersionDeckTests: DeckTestWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    // MARK: - L1, L2: Gate und Schalter vor jedem Zugriff

    @Test func l1BuildGateZuKeinZugriffUndKeineGruppierung() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        let calls = DeckReadCounter()
        let result = try await deck("a", open: false, probe: .init(generationReader: countingReader(calls)))
        #expect(result == .ungrouped)
        #expect(calls.value == 0, "unterhalb der Fassade kein titelweiter Zugriff")
        // Auch „alles gesperrt" hat bei geschlossenem Tor keine Aussage.
        #expect(try await deck("a", locks: .lockEverything, open: false) == .ungrouped)
    }

    @Test func l2NutzerschalterAusKeinZugriffUndKeineGruppierung() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        let calls = DeckReadCounter()
        let result = try await deck("a", enabled: false, probe: .init(generationReader: countingReader(calls)))
        #expect(result == .ungrouped)
        #expect(calls.value == 0)
        #expect(ids(try await deck("a")) == ["a", "b"], "Gegenprobe: beide offen")
    }

    // MARK: - L3: Einstiegsfassung

    @Test func l3DerEinstiegStehtImDeckUndEineFremdeKennungBleibtDraussen() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        row("x", group: "G", order: 3, key: "t:2")
        #expect(ids(try await deck("b")) == ["a", "b"])
        #expect(ids(try await deck("x")) == ["x"])
    }

    @Test func l3EinstiegAusserhalbDerListeGibtKeinDeck() async throws {
        row("a", group: "Versteckt", order: 1)
        row("b", group: "G", order: 2)
        hide("Versteckt")
        #expect(try await deck("a") == .ungrouped, "das Deck bliebe sonst nicht bei der geöffneten Fassung")
        #expect(ids(try await deck("b")) == ["b"])
    }

    @Test func l3KeineKatalogzeileGibtKeinDeckUndBleibtOhneUrteil() async throws {
        row("a", group: "G", order: 1)
        // Ein fertiger Download ohne Katalogzeile (K5): keine Aussage, auch unter Sperre.
        #expect(try await deck("geloescht") == .ungrouped)
        #expect(try await deck("geloescht", locks: enforced(locked: ["G"])) == .ungrouped)
    }

    @Test func l3LeereOderUneindeutigeKennungDesEinstiegsGibtKeinDeck() async throws {
        row("leer", group: "G", order: 1, key: "")
        row("zwei", group: "G", order: 2, key: "t:1")
        row("zwei", group: "H", order: 3, key: "t:9")
        row("eins", group: "G", order: 4, key: "t:1")
        #expect(try await deck("leer") == .ungrouped)
        #expect(try await deck("zwei") == .ungrouped, "zwei Kennungen: nicht eindeutig")
        #expect(ids(try await deck("eins")) == ["eins"], "die uneindeutige Fassung fehlt auch in der Liste")
    }

    // MARK: - L4: Sperrstand

    @Test func l4GesperrteKategorieErscheintNichtAlsFassung() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Gesperrt", order: 2)
        #expect(ids(try await deck("a", locks: enforced(locked: ["Gesperrt"]))) == ["a"])
        #expect(ids(try await deck("a", locks: .unlocked)) == ["a", "b"])
    }

    @Test func l4AllesGesperrtSchliesstDenEinstiegAusOhneAbfrage() async throws {
        row("a", group: "G", order: 1)
        let calls = DeckReadCounter()
        let result = try await deck(
            "a", locks: .lockEverything, probe: .init(generationReader: countingReader(calls))
        )
        #expect(result == .entryExcluded)
        #expect(calls.value == 0)
    }

    @Test func l4EinstiegInGesperrterKategorieIstStrengAusgeschlossenNichtUngruppiert() async throws {
        row("a", group: "Gesperrt", order: 1)
        row("b", group: "Frei", order: 2)
        #expect(try await deck("a", locks: enforced(locked: ["Gesperrt"])) == .entryExcluded)
    }

    // MARK: - L6: Generationsmarker

    @Test func l6MarkerwechselLiefertNurDieNeueGeneration() async throws {
        let (old, new) = (UUID(), UUID())
        row("alt", group: "G", order: 1, generation: old)
        row("neu", group: "G", order: 2, generation: new)
        row("neu2", group: "G", order: 3, generation: new)
        let calls = Mutex(0)
        let reader: ChannelFetch.GenerationReader = { _, _ in
            calls.withLock { value -> UUID in
                value += 1
                return value == 1 ? old : new
            }
        }
        #expect(ids(try await deck("neu", probe: .init(generationReader: reader))) == ["neu", "neu2"])
    }

    @Test func l6DauerhaftWechselnderMarkerWirftNieEinDeck() async throws {
        row("a", group: "G")
        let reader: ChannelFetch.GenerationReader = { _, _ in UUID() }
        await #expect(throws: ChannelCacheError.inconsistentRead) {
            _ = try await deck("a", probe: .init(generationReader: reader))
        }
    }

    // MARK: - L7: Kennungs-Stempel

    @Test func l7NichtAktuellerStempelGibtKeinDeck() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        #expect(try await deck("a") == .ungrouped)
    }

    @Test func l7StempelWechseltWaehrendDerLesungLeeresDeck() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        try container.mainContext.save()
        let container = self.container
        let flip: @Sendable () -> Void = {
            let context = ModelContext(container)
            if let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first {
                meta.setTitleKeyVersion(0, for: .vod)
                try? context.save()
            }
        }
        #expect(try await deck("a", probe: .init(afterRows: flip)) == .ungrouped)
    }

    /// Der Stempel wird vor der Zeilenabfrage des Einstiegs gelesen. Der
    /// Haken liegt unmittelbar vor dieser Abfrage und stellt den Stempel auf aktuell; wäre der Stempel erst
    /// danach gelesen, gäbe es ein Deck.
    @Test func l7StempelWirdVorDemEinstiegGelesenWechselNachDerErstenLesungZaehltNicht() async throws {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        try container.mainContext.save()
        let container = self.container
        let saved = Mutex(false)
        let flip: @Sendable () -> Void = {
            let context = ModelContext(container)
            guard let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first else { return }
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
            do {
                try context.save()
                saved.withLock { $0 = true }
            } catch {
                saved.withLock { $0 = false }
            }
        }
        #expect(try await deck("a", probe: .init(beforeEntryRows: flip)) == .ungrouped)
        #expect(saved.withLock { $0 }, "der Haken hat den aktuellen Stempel wirklich gespeichert")
        #expect(ids(try await deck("a")) == ["a", "b"], "Gegenprobe: mit aktuellem Stempel gibt es das Deck")
    }

    @Test func l7VeralteterStempelSchliesstEinenGesperrtenEinstiegTrotzdemAus() async throws {
        row("a", group: "Gesperrt", order: 1)
        row("b", group: "Frei", order: 2)
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        #expect(try await deck("a", locks: enforced(locked: ["Gesperrt"])) == .entryExcluded)
        #expect(try await deck("b", locks: enforced(locked: ["Gesperrt"])) == .ungrouped)
    }

    // MARK: - L11 (Wiederholung): Ausblendungen je Versuch

    @Test func l11AusblendungWaehrendDesMarkerwechselsGiltImWiederholungsversuch() async throws {
        let (old, new) = (UUID(), UUID())
        row("a", group: "Frei", order: 1, generation: new)
        row("h", group: "Versteckt", order: 2, generation: new)
        try container.mainContext.save()
        func reader() -> ChannelFetch.GenerationReader {
            let calls = Mutex(0)
            return { _, _ in
                calls.withLock { value -> UUID in
                    value += 1
                    return value == 1 ? old : new
                }
            }
        }
        // Kontrolllesung ohne Änderung: Die neue Generation enthält die Fassung.
        #expect(ids(try await deck("a", probe: .init(generationReader: reader()))) == ["a", "h"])

        let (container, source) = (self.container, self.source)
        let started = Mutex(0)
        let hideOnSecond: @Sendable () -> Void = {
            guard started.withLock({ value -> Bool in value += 1; return value == 2 }) else { return }
            let context = ModelContext(container)
            context.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Versteckt"))
            do { try context.save() } catch { Issue.record("Ausblendung nicht gespeichert: \(error)") }
        }
        let result = try await deck("a", probe: .init(generationReader: reader(), attemptStarted: hideOnSecond))
        #expect(ids(result) == ["a"], "die erst zum zweiten Versuch ausgeblendete Kategorie liefert keine Zeile")
        #expect(started.withLock { $0 } == 2, "genau zwei Versuche")
    }

    /// Ein Abfragefehler (hier der Marker-Lesung) wird unmittelbar weitergereicht: kein Deck, keine
    /// Wiederholung, nie eine Freigabe.
    @Test func l6AbfragefehlerWirdUnmittelbarWeitergereichtOhneWiederholung() async throws {
        struct Boom: Error {}
        row("a", group: "G")
        let calls = DeckReadCounter()
        let reader: ChannelFetch.GenerationReader = { _, _ in
            calls.hit()
            throw Boom()
        }
        await #expect(throws: Boom.self) {
            _ = try await deck("a", probe: .init(generationReader: reader))
        }
        #expect(calls.value == 1, "keine Wiederholung nach dem Fehler")
    }

    // MARK: - L8: Zeilen mit der Kennung

    @Test func l8NurZeilenDerKennungInPlaylistReihenfolgeMitDeckel() async throws {
        for index in 0..<130 { row("s\(index)", group: "G", order: index) }
        row("fremd", group: "G", order: 5, key: "t:2")
        let result = try #require(try await deck("s3").deck)
        #expect(result.versions.map(\.streamID) == (0..<24).map { "s\($0)" })
        #expect(result.scope.titleKey == key)
        #expect(result.generation == generation)
        #expect(try await deck("s100") == .ungrouped, "ein Einstieg hinter dem Deckel steht nicht in der Liste")
    }

    // MARK: - L9: alle Zeilen der Streams

    @Test func l9DublettenInGesperrterKategorieMachenDieFassungUnfrei() async throws {
        row("a", group: "Frei", order: 1)
        row("d", group: "Frei", order: 2)
        row("d", group: "Gesperrt", order: 3)
        row("f", group: "Frei", order: 4)
        row("f", group: "AuchFrei", order: 5)
        let locks = enforced(locked: ["Gesperrt"])
        #expect(ids(try await deck("a", locks: locks)) == ["a", "f"], "d fehlt ganz; f steht einmal")
        #expect(try await deck("d", locks: locks) == .entryExcluded, "auch als Einstieg: streng ausgeschlossen")
    }

    @Test func l9EinzelsperreEinesStreamsSchliesstSeineFassungAus() async throws {
        row("a", group: "G", order: 1)
        row("e", group: "G", order: 2)
        #expect(ids(try await deck("a", locks: enforced(channels: ["e"]))) == ["a"])
    }

    @Test func l9ZweiKennungenAmSelbenStreamSchliessenDieFassungAus() async throws {
        row("a", group: "G", order: 1)
        row("m", group: "G", order: 2)
        row("m", group: "H", order: 3, key: "t:9")
        #expect(ids(try await deck("a")) == ["a"], "nicht eindeutig: keine Fassung dieses Titels")
    }

    // MARK: - L10: Gruppenzeilen (Erwachsenen-Erkennung)

    @Test func l10ErkannteErwachsenenKategorieFehltFreigabeBringtSieZurueck() async throws {
        row("a", group: "Frei", order: 1)
        row("x", group: "Spezial", order: 2)
        groupRow("Spezial", count: 10, adult: 6)
        #expect(ids(try await deck("a", locks: enforced())) == ["a"])
        #expect(ids(try await deck("a", locks: enforced(exempt: ["Spezial"]))) == ["a", "x"])
        #expect(ids(try await deck("a", locks: enforced(recognized: false))) == ["a", "x"])
    }

    // MARK: - L11: Ausblendung, Anbieter-Marker, Promo

    @Test func l11AusgeblendeteKategorieMarkerUndPromoTitelFehlen() async throws {
        row("frei", group: "Frei", order: 1)
        row("versteckt", group: "Versteckt", order: 2)
        row("marker", group: "## Anbieter", order: 3)
        row("promo", group: "Frei", order: 4, name: "#### Neu ab 2026 ####")
        hide("Versteckt")
        #expect(ids(try await deck("frei")) == ["frei"])
    }

    // MARK: - L21: aktive Quelle

    @Test func l21NurDieQuelleDesEinstiegsZaehlt() async throws {
        let other = UUID()
        let meta = CachedSourceMeta(sourceID: other, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        container.mainContext.insert(meta)
        row("a", group: "G", order: 1)
        row("a", group: "G", order: 1, source: other)
        row("b", group: "G", order: 2, source: other)
        #expect(ids(try await deck("a")) == ["a"])
        #expect(ids(try await deck("a", source: other)) == ["a", "b"])
    }
}
