import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4b (Plan §25.6, §25.11 T6/T7, §25.12): der Titelstand-Leser R1 bis R15 und die Zählung der Abrufgruppen.
/// Der Einstieg ist immer „a“ (Fassungen „a“, „b“, „c“ mit der Kennung „t:1“); eine Stunde Film hat 6000 Sekunden.
@MainActor
@Suite struct TitleStandReaderTests: DeckTestWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    private func progress(
        _ id: String, key: String? = "t:1", position: Double = 1800, duration: Double = 6000, updated: TimeInterval = 0,
        finished: Bool = false, source: UUID? = nil, kind: ChannelKind = .vod, parent: String? = nil
    ) {
        let row = WatchProgress(
            streamID: id, sourceID: source ?? self.source, kind: kind, positionSeconds: position,
            durationSeconds: duration, finished: finished
        )
        TitleWorld.prefill(row, key: key, parent: parent)
        row.updatedAt = Date(timeIntervalSince1970: 1_000_000 + updated)
        container.mainContext.insert(row)
    }

    private func stand(
        _ entry: String = "a", locks: ContentLockSnapshot = .off, enabled: Bool = true, open: Bool = true,
        probe: ChannelCacheRepository.StandReadProbe = .init()
    ) async throws -> TitleStandReading {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let ref = TitleEntryRef.film(sourceID: source, streamID: entry)
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.titleStand(entry: ref, locks: locks, userEnabled: enabled, probe: probe)
        }
    }

    private func foreignID(_ reading: TitleStandReading) -> String? {
        if case .foreign(let snapshot) = reading.title { return snapshot.streamID }
        return nil
    }

    private func threeVersions() {
        row("a", group: "G", order: 1)
        row("b", group: "G", order: 2)
        row("c", group: "G", order: 3)
    }

    // MARK: - R1, R2, R3: Schnellweg, jünger, älter

    @Test func r1KeineZweiteFassungIstSchnellwegOhneFortschrittsabruf() async throws {
        row("a", group: "G", order: 1)
        progress("a", updated: 5)
        let fetched = DeckReadCounter()
        let reading = try await stand(probe: .init(progressFetched: { fetched.hit() }))
        #expect(reading == .own)
        #expect(fetched.value == 0, "ohne zweite Fassung kein Fortschrittsabruf")
    }

    @Test func r2FremderJuengererStandGewinntMitEigenemStandAlsRueckfall() async throws {
        threeVersions()
        progress("a", position: 300, updated: 1)
        progress("b", position: 2400, updated: 9)
        let reading = try await stand()
        #expect(foreignID(reading) == "b")
        #expect(reading.ownSnapshot?.positionSeconds == 300)
    }

    @Test func r3FremderAeltererStandGewinntNicht() async throws {
        threeVersions()
        progress("a", position: 300, updated: 9)
        progress("b", position: 2400, updated: 1)
        #expect(try await stand() == .own)
    }

    // MARK: - R4, R5, R6: Sperre

    @Test func r4StandAusGesperrterFassungIstUnsichtbarUndKehrtMitFreigabeZurueck() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Gesperrt", order: 2)
        progress("b", position: 2400, updated: 9)
        #expect(try await stand(locks: enforced(locked: ["Gesperrt"])) == .own, "E4: gesperrt heißt unsichtbar")
        #expect(foreignID(try await stand(locks: enforced())) == "b", "ohne greifende Sperre sichtbar")
        #expect(foreignID(try await stand(locks: enforced(exempt: ["Gesperrt"]))) == "b", "freigegeben: wieder sichtbar")
    }

    @Test func r5DubletteInGesperrterKategorieMachtDieFassungUnsichtbar() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("b", group: "Gesperrt", order: 3)
        progress("b", position: 2400, updated: 9)
        #expect(try await stand(locks: enforced(locked: ["Gesperrt"])) == .own)
        #expect(foreignID(try await stand(locks: .off)) == "b")
    }

    @Test func r6AllesGesperrtUndErwachsenenKategorieGebenKeinenFremdstand() async throws {
        threeVersions()
        row("x", group: "Spezial", order: 4)
        groupRow("Spezial", count: 10, adult: 6)
        progress("b", position: 2400, updated: 5)
        progress("x", position: 3000, updated: 9)
        let fetched = DeckReadCounter()
        #expect(try await stand(locks: .lockEverything, probe: .init(progressFetched: { fetched.hit() })) == .own)
        #expect(fetched.value == 0)
        #expect(foreignID(try await stand(locks: enforced())) == "b", "die erkannte Erwachsenen-Kategorie zählt nicht")
    }

    // MARK: - R7, R8, R9: Stempel, Generation, Einstieg

    @Test func r7StempelAltOderWechseltErgibtEigenen() async throws {
        threeVersions()
        progress("b", position: 2400, updated: 9)
        let stale = try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>())
        stale.forEach { $0.setTitleKeyVersion(TitleIdentity.ruleVersion - 1, for: .vod) }
        #expect(try await stand() == .own, "Stempel nicht aktuell")
        stale.forEach { $0.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod) }
        let (container, source) = (self.container, self.source)
        let flip = Mutex(0)
        let probe = ChannelCacheRepository.StandReadProbe(deck: .init(afterRows: {
            guard flip.withLock({ value -> Bool in value += 1; return value == 1 }) else { return }
            let context = ModelContext(container)
            let metas = (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? []
            metas.filter { $0.sourceID == source }.forEach { $0.setTitleKeyVersion(TitleIdentity.ruleVersion - 1, for: .vod) }
            try? context.save()
        }))
        #expect(try await stand(probe: probe) == .own, "Stempel wechselt während der Klammer")
    }

    @Test func r8GenerationswechselWiederholtUndUnsteterMarkerErgibtEigenen() async throws {
        let (old, new) = (UUID(), UUID())
        row("a", group: "G", order: 1, generation: new)
        row("b", group: "G", order: 2, generation: new)
        progress("b", position: 2400, updated: 9)
        let calls = Mutex(0)
        let reader: ChannelFetch.GenerationReader = { _, _ in
            calls.withLock { value -> UUID in
                value += 1
                return value == 1 ? old : new
            }
        }
        #expect(foreignID(try await stand(probe: .init(deck: .init(generationReader: reader)))) == "b")
        let unstable: ChannelFetch.GenerationReader = { _, _ in UUID() }
        #expect(try await stand(probe: .init(deck: .init(generationReader: unstable))) == .own, "Klammerfehler ist nie ein Stand")
    }

    @Test func r9EinstiegOhneZeileUndUneindeutigeKennungErgebenEigenen() async throws {
        row("b", group: "G", order: 2)
        row("c", group: "G", order: 3)
        progress("b", position: 2400, updated: 9)
        #expect(try await stand("fehlt") == .own, "kein Einstieg im Katalog (etwa ein Download)")
        row("a", group: "G", order: 1)
        row("a", group: "H", order: 4, key: "t:9")
        #expect(try await stand("a") == .own, "zwei Kennungen am selben Stream")
    }

    // MARK: - R10, R11, R12: Duplikate, Kennung

    @Test func r10DuplikateMitFertigmarkerUndReaktivierung() async throws {
        threeVersions()
        progress("b", position: 2400, updated: 9, finished: true)
        progress("b", position: 2000, updated: 3)
        #expect(try await stand().title == .seen, "der jüngste Duplikat-Stand ist fertig: gesehen")
        progress("b", position: 100, updated: 20)
        #expect(foreignID(try await stand()) == "b", "die jüngere Reaktivierung gewinnt über den alten Fertigmarker")
    }

    @Test func r11GespeicherteKennungUngleichAnkerkennungRechnetNichtZu() async throws {
        threeVersions()
        progress("b", key: "t:9", position: 2400, updated: 9)
        #expect(try await stand() == .own, "gesetzte Kennung wird nie überschrieben und zählt nicht")
        progress("c", key: nil, position: 2100, updated: 5)
        #expect(foreignID(try await stand()) == "c", "leere Kennung gehört über den bestätigten Anker dazu")
    }

    @Test func r12OffeneKennungDerDuplikateBringtDenStreamNieZumTitel() async throws {
        threeVersions()
        progress("b", key: "t:1", position: 2400, updated: 9)
        progress("b", key: "t:9", position: 2400, updated: 8)
        #expect(try await stand() == .own)
    }

    // MARK: - R16 (B-955): Der ausgegebene Stand trägt seine Identität selbst

    @Test func r16JuengereUngestempelteZeileMitAelteremGestempeltemDuplikatZaehltNicht() async throws {
        threeVersions()
        // Neu vergebene Filmkennung: Das ältere Duplikat ist gestempelt, die jüngere Zeile (früherer Film) nicht.
        progress("b", key: "t:1", position: 100, updated: 2)
        progress("b", key: nil, position: 2400, updated: 9)
        #expect(try await stand() == .own, "der Gewinner trägt die Kennung nicht selbst: ganzer Stream raus")
        progress("c", key: "t:1", position: 2100, updated: 5)
        #expect(foreignID(try await stand()) == "c", "eine Fassung mit eigener Kennung zählt weiter")
    }

    @Test func r16bJuengereGestempelteZeileUndDurchgehendUngestempelterStreamZaehlen() async throws {
        threeVersions()
        progress("b", key: nil, position: 100, updated: 2)
        progress("b", key: "t:1", position: 2400, updated: 9)
        #expect(foreignID(try await stand()) == "b", "der jüngste Stand trägt die Kennung selbst")
        progress("c", key: nil, position: 2100, updated: 12)
        progress("c", key: nil, position: 900, updated: 4)
        #expect(foreignID(try await stand()) == "c", "durchgehend ungestempelt: über den bestätigten Anker (K1)")
    }

    @Test func r16cGewinnerOhneElternserieDesDuplikatsZaehltNicht() async throws {
        threeVersions()
        progress("b", key: "t:1", position: 100, updated: 2, parent: "s:7")
        progress("b", key: "t:1", position: 2400, updated: 9)
        #expect(try await stand() == .own, "die gefaltete Elternserie fehlt dem Gewinner")
    }

    @Test func r16dEigeneFassungMitGemischtenDuplikatenBleibtEigenerStand() async throws {
        threeVersions()
        progress("a", key: "t:1", position: 100, updated: 2)
        progress("a", key: nil, position: 300, updated: 9)
        progress("b", key: "t:1", position: 2400, updated: 5)
        #expect(try await stand() == .own, "der eigene Stand ist ohnehin der eigene und bleibt der jüngste")
    }

    // MARK: - R13: andere Art, andere Quelle

    @Test func r13AndereArtUndAndereQuelleZaehlenNicht() async throws {
        threeVersions()
        progress("b", position: 2400, updated: 9, kind: .series)
        progress("c", position: 2400, updated: 9, source: UUID())
        #expect(try await stand() == .own)
    }

    // MARK: - R14: Rang spielt keine Rolle (T6)

    @Test func r14PassenderStandHinter150JuengerenAnderenTitelnWirdGefunden() async throws {
        threeVersions()
        progress("b", position: 2400, updated: 1)
        for index in 0..<150 {
            row("z\(index)", group: "G", order: 10 + index, key: "t:z\(index)")
            progress("z\(index)", key: "t:z\(index)", position: 100, updated: 100 + Double(index))
        }
        #expect(foreignID(try await stand()) == "b", "kein Rangdeckel, keine Lücke")
        progress("c", position: 2500, updated: 2, finished: true)
        #expect(try await stand().title == .seen, "auch ein Fertigmarker hinter 150 jüngeren anderen Titeln")
    }

    // MARK: - R15: Tor zu

    @Test func r15ToorUndSchalterZuGebenOhneAbfrageDenEigenenWeg() async throws {
        threeVersions()
        progress("b", position: 2400, updated: 9)
        let calls = DeckReadCounter()
        let probe = ChannelCacheRepository.StandReadProbe(deck: .init(generationReader: countingReader(calls)))
        #expect(try await stand(open: false, probe: probe) == .own)
        #expect(try await stand(enabled: false, probe: probe) == .own)
        #expect(calls.value == 0, "unterhalb der Fassade kein Zugriff")
    }

    // MARK: - T7: Abrufgruppen für Schnellweg, Treffer und Wiederholung (gemischte Fixture)

    @Test func t7AbrufgruppenZaehlenFuerSchnellwegTrefferUndWiederholung() async throws {
        // Gemischt: Duplikate, eine erkannte Erwachsenen-Kategorie und ein Fertigmarker.
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("b", group: "Frei2", order: 3)
        row("x", group: "Spezial", order: 4)
        groupRow("Spezial", count: 10, adult: 6)
        progress("b", position: 2400, updated: 9)
        progress("b", position: 2000, updated: 3)
        progress("x", position: 3000, updated: 20, finished: true)

        struct Counts { let attempts: Int, progress: Int }
        func counts(entry: String, reader: ChannelFetch.GenerationReader? = nil) async throws -> Counts {
            let (markers, attempts, fetched) = (DeckReadCounter(), DeckReadCounter(), DeckReadCounter())
            let counting = countingReader(markers)
            let probe = ChannelCacheRepository.StandReadProbe(
                deck: .init(generationReader: reader ?? counting, attemptStarted: { attempts.hit() }),
                progressFetched: { fetched.hit() }
            )
            _ = try await stand(entry, locks: enforced(), probe: probe)
            return Counts(attempts: attempts.value, progress: fetched.value)
        }
        let hit = try await counts(entry: "a")
        #expect(hit.attempts == 1 && hit.progress == 1, "Treffer: ein Versuch, eine Fortschrittsabfrage (24 IDs, ein Block)")
        row("solo", group: "Frei", order: 9, key: "t:solo")
        let fast = try await counts(entry: "solo")
        #expect(fast.attempts == 1 && fast.progress == 0, "Schnellweg: ein Versuch, keine Fortschrittsabfrage")
        let (old, new) = (UUID(), generation)
        let calls = Mutex(0)
        let flip: ChannelFetch.GenerationReader = { _, _ in calls.withLock { value -> UUID in value += 1; return value == 1 ? old : new } }
        let retry = try await counts(entry: "a", reader: flip)
        #expect(retry.attempts == 2 && retry.progress == 1, "Wiederholung: zwei Versuche, weiterhin eine Fortschrittsabfrage")
    }
}
