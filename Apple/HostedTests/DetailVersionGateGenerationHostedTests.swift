import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die Generation des Debug-Öffners auf der gehosteten Seite** (B-908 P4a-2): Umschalten zu
/// und auf ohne Warten und ohne Lesen dazwischen entwertet alte Tipps und angehaltene alte Leser.
@Suite(.serialized) @MainActor struct DetailVersionGateGenerationHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Zu und wieder auf **ohne Warten und ohne Lesen dazwischen**. Der alte Tipp wird
    /// synchron vor dem Ersatzlauf ausgelöst und abgelehnt; ein angehaltener alter Leser speichert nichts.
    @Test func b5ZuUndAufOhneLesenDazwischenEntwertetTippUndLeser() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (toB, stale) = try #require(choice(hosted, "b"))
            TitleGroupingReadGate.setDebugOverride(false)
            TitleGroupingReadGate.setDebugOverride(true)
            stale(toB)   // synchron, vor jedem Ersatzlauf und ohne Lesezugriff zwischen den Wechseln
            await settle()
            #expect(!reader.calls.contains("b"), "alter Tipp abgelehnt")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    @Test func b5AngehaltenerAlterLeserSpeichertNachSchnellemZuAufNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            reader.holdNext(1)
            let hosted = try host(reader: reader)
            await settle { reader.calls.count == 1 }
            TitleGroupingReadGate.setDebugOverride(false)
            TitleGroupingReadGate.setDebugOverride(true)   // ohne Lesen dazwischen
            reader.release()
            await settle { shownID(hosted) == "a" }
            let runs = hosted.probe.frames.compactMap(\.presentation).map(\.token.run)
            #expect(!runs.contains(1), "der alte Lauf hat nichts gespeichert: \(runs)")
            await hosted.close()
        }
    }
}

/// **Der Titelstand der gehosteten Filmseite** (B-908 P4b, Plan §25.6): H1 bis H10. Die echte Hülle mit der echten Seite;
/// Deck- und Standleser sind Nähte, der Abspielen-Knopf meldet seine Werte und seinen Weg an die Prüfnaht.
@Suite(.serialized) @MainActor struct DetailVersionStandHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func snapshot(_ id: String, position: Double, duration: Double = 6_000) async throws -> WatchProgressSnapshot {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(WatchProgress(
            streamID: id, sourceID: sourceSnapshot.id, kind: .vod, positionSeconds: position, durationSeconds: duration
        ))
        try context.save()
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: id, sourceID: sourceSnapshot.id, kind: .vod)
        )
    }

    private func foreign(_ id: String = "b", position: Double = 2_400) async throws -> TitleStandReading {
        TitleStandReading(title: .foreign(try await snapshot(id, position: position)), ownSnapshot: nil)
    }

    private func seedOwn(_ position: Double) -> (ModelContainer) throws -> Void {
        let source = sourceSnapshot.id
        return { container in
            let context = ModelContext(container)
            context.insert(WatchProgress(
                streamID: "a", sourceID: source, kind: .vod, positionSeconds: position, durationSeconds: 6_000
            ))
            try context.save()
        }
    }

    private func facts(_ hosted: DetailVersionHosted) -> DetailVersionProbe.Start? { hosted.probe.starts.last }

    private func ready(_ hosted: DetailVersionHosted, choice: Bool) -> Bool {
        facts(hosted).map { $0.enabled && $0.requiresChoice == choice } ?? false
    }

    private func newHost(
        _ standReader: DetailVersionStandReader, entry: String = "a", model: ParentalControlModel? = nil,
        seed: @escaping (ModelContainer) throws -> Void = { _ in }
    ) throws -> DetailVersionHosted {
        let reader = DetailVersionDeckReader()
        provide(reader, ids: ["a", "b"])
        return try host(reader: reader, entry: entry, model: model, standReader: standReader, seed: seed)
    }

    // MARK: - H1, H10: Betriebsart aus, Tor zu, Plattform-Naht aus

    @Test func h1BetriebsartAusTorZuUndPlattformNahtAusLesenNieUndZeigenDenEigenenStand() async throws {
        let standReader = DetailVersionStandReader()
        standReader.set(try await foreign(), for: "a")
        try await withDebugGate(true) {
            for visit in [
                DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: false),
                DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true, platformAllows: false)
            ] {
                let hosted = try host(reader: DetailVersionDeckReader(), visit: visit, standReader: standReader, seed: seedOwn(600))
                await settle()
                #expect(standReader.calls.isEmpty, "Betriebsart aus und Plattform-Naht aus: null Titelabrufe")
                await hosted.close()
            }
        }
        try await withDebugGate(false) {
            let hosted = try newHost(standReader, seed: seedOwn(600))
            await settle { facts(hosted)?.enabled == true }
            #expect(standReader.calls.isEmpty, "Tor zu: null Titelabrufe")
            #expect(ready(hosted, choice: true), "Knopf und Dialog hängen wörtlich am eigenen Fortschritt")
            #expect(facts(hosted)?.remaining == 5_400)
            await hosted.close()
        }
    }

    // MARK: - H2, H3: Fremdstand, Knopf inaktiv bis erledigt

    @Test func h2FremdstandZeigtFortsetzenRestzeitUndVoiceOverAusEinemStand() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let hosted = try newHost(standReader)
            await settle { ready(hosted, choice: true) }
            #expect(ready(hosted, choice: true))
            #expect(facts(hosted)?.remaining == 3_600)
            // Derselbe Stand als eigener Fortschritt: Beschriftung, VoiceOver-Satz und Restzeit sind gleich.
            let own = try newHost(DetailVersionStandReader(), seed: seedOwn(2_400))
            await settle { ready(own, choice: true) }
            #expect(facts(hosted)?.label == facts(own)?.label)
            #expect(facts(hosted)?.accessibilityLabel == facts(own)?.accessibilityLabel)
            #expect(facts(hosted)?.remaining == facts(own)?.remaining)
            await hosted.close()
            await own.close()
        }
    }

    @Test func h3KnopfBleibtInaktivBisDerStandlaufErledigtIst() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            standReader.holdNext(1)
            let hosted = try newHost(standReader)
            await settle()
            #expect(facts(hosted) != nil && facts(hosted)?.enabled == false, "Fortschritt gelesen, Standlauf nicht")
            standReader.release()
            await settle { ready(hosted, choice: true) }
            #expect(ready(hosted, choice: true))
            await hosted.close()
        }
    }

    // MARK: - H4: kein übernommener, aber ein frisch gelesener Titelstand

    @Test func h4SeiteBBeginntFrischOhneUebernommenenZustand() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b", "c"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { shownID(hosted) == "b" }
            let presentation = try #require(hosted.probe.frames.last?.presentation)
            #expect(presentation.token.run == 1 && presentation.token.visit == 1, "die Seite B ist neu aufgebaut")
            await hosted.close()
        }
    }

    @Test func h4bFrischGelesenerTitelstandAufB() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign("a", position: 1_200), for: "b")
            let hosted = try newHost(standReader)
            await settle { shownID(hosted) == "a" && facts(hosted)?.enabled == true }
            #expect(ready(hosted, choice: false), "Seite A: eigener Stand, nichts")
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { ready(hosted, choice: true) }
            #expect(standReader.calls == ["a", "b"], "die Seite B liest ihren eigenen Titelstand")
            #expect(facts(hosted)?.remaining == 4_800)
            await hosted.close()
        }
    }

    // MARK: - H5, H6: Stempel, vertauschte Antworten

    @Test func h5KatalogzaehlerEntwertetDenFremdstandSofortUndEinNeuerLaufStelltIhnWiederHer() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let hosted = try newHost(standReader, model: model)
            await settle { ready(hosted, choice: true) }
            standReader.holdNext(1)
            model.noteCatalogChanged()
            await settle { facts(hosted)?.enabled == false }
            #expect(facts(hosted)?.enabled == false && facts(hosted)?.requiresChoice == false, "synchron der eigene Stand, Knopf inaktiv")
            standReader.release()
            await settle { ready(hosted, choice: true) }
            #expect(ready(hosted, choice: true))
            await hosted.close()
        }
    }

    @Test func h6VertauschteAntwortenDerAelterenLaufUeberschreibtNichts() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            standReader.holdNext(1)
            let hosted = try newHost(standReader, model: model)
            await settle { standReader.calls.count == 1 }
            standReader.set(.own, for: "a")
            model.noteCatalogChanged()
            await settle { standReader.calls.count == 2 && ready(hosted, choice: false) }
            standReader.release()
            await settle()
            #expect(ready(hosted, choice: false), "der ältere Erfolg wird verworfen")
            await hosted.close()
        }
    }

    // MARK: - H7: Antworten des Startdialogs (T4)

    @Test func h7DialogAntwortUnterschiedetEntwertetenFremdstandUndErsetztenBesuch() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let hosted = try newHost(standReader, model: model)
            hosted.probe.recordsOnly = true
            await settle { ready(hosted, choice: true) }
            let press = try #require(hosted.probe.play)
            press(.automatic)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: true))
            // Fremdstand entwertet, Ziel unverändert: Der Player startet, liest aber nicht titelweit.
            model.noteCatalogChanged()
            press(.automatic)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: false))
            await hosted.close()
        }
    }

    @Test func h7BesuchErsetztKeineAntwortOeffnetEinenPlayer() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let hosted = try host(reader: reader, standReader: standReader)
            hosted.probe.recordsOnly = true
            await settle { ready(hosted, choice: true) && shownID(hosted) == "a" }
            let dialogOfA = try #require(hosted.probe.play)
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { shownID(hosted) == "b" }
            dialogOfA(.automatic)
            dialogOfA(.fromStart)
            #expect(hosted.probe.opened.isEmpty, "die Antwort der ersetzten Seite öffnet nichts")
            await hosted.close()
        }
    }

    // MARK: - H8: Seitenwechsel bei laufendem Lauf

    @Test func h8SeitenwechselBeiLaufendemStandlaufDerAlteLaufSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            standReader.holdNext(1)
            let hosted = try newHost(standReader)
            await settle { shownID(hosted) == "a" && standReader.calls.count == 1 }
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { shownID(hosted) == "b" && ready(hosted, choice: false) }
            standReader.release()
            await settle()
            #expect(ready(hosted, choice: false), "Seite B behält ihren eigenen Stand")
            await hosted.close()
        }
    }

    // MARK: - H9: Debug-Tor

    @Test func h9DebugToorZuUndAufEntwertetUndLiestNeu() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let hosted = try newHost(standReader)
            await settle { ready(hosted, choice: true) }
            TitleGroupingReadGate.setDebugOverride(false)
            await settle { ready(hosted, choice: false) }
            #expect(ready(hosted, choice: false), "Tor zu: wörtlich der eigene Fortschritt, Knopf aktiv")
            standReader.holdNext(1)
            TitleGroupingReadGate.setDebugOverride(true)
            await settle { facts(hosted)?.enabled == false }
            #expect(facts(hosted)?.enabled == false, "Tor wieder auf: kein alter Stand, erst der neue Lauf")
            standReader.release()
            await settle { ready(hosted, choice: true) }
            #expect(ready(hosted, choice: true))
            await hosted.close()
        }
    }
}

/// **Der Startdialog hält den Stand, den er anbot** (B-908 P4b): Besuchsnummer, Stempel und
/// Laufnummer des Standlaufs beim Öffnen. Die Prüfung sitzt an der Präsentationsstelle (`showPlayer`): Wird der Stand
/// entwertet und ein neuer Lauf **vor** der Bestätigung abgeschlossen, startet der Player beim eigenen Stand —
/// nie mit dem Titelstand des späteren Laufs.
@Suite(.serialized) @MainActor struct DetailVersionStartOfferHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func foreign() async throws -> TitleStandReading {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(WatchProgress(
            streamID: "b", sourceID: sourceSnapshot.id, kind: .vod, positionSeconds: 2_400, durationSeconds: 6_000
        ))
        try context.save()
        let snapshot = try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: "b", sourceID: sourceSnapshot.id, kind: .vod)
        )
        return TitleStandReading(title: .foreign(snapshot), ownSnapshot: nil)
    }

    private func ready(_ hosted: DetailVersionHosted) -> Bool {
        hosted.probe.starts.last.map { $0.enabled && $0.requiresChoice } ?? false
    }

    enum Change: CaseIterable, CustomTestStringConvertible {
        case lockRevision, catalogEpoch, gateOffAndOn
        var testDescription: String { String(describing: self) }
    }

    private func apply(_ change: Change, model: ParentalControlModel) async {
        switch change {
        case .lockRevision: _ = await model.setUpPINForVersionTests("1234")
        case .catalogEpoch: model.noteCatalogChanged()
        case .gateOffAndOn:
            TitleGroupingReadGate.setDebugOverride(false)
            TitleGroupingReadGate.setDebugOverride(true) // zu und wieder auf, ohne Lesen dazwischen
        }
    }

    @Test(
        "Dialog unter fremdem Stand geöffnet, Stand entwertet, neuer Standlauf abgeschlossen, alter Dialog bestätigt: Start beim eigenen Stand",
        arguments: Change.allCases
    )
    func staleDialogStartsAtTheOwnStandAfterANewRunSettled(change: Change) async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model, standReader: standReader)
            hosted.probe.recordsOnly = true
            await settle { ready(hosted) }
            let open = try #require(hosted.probe.openChoice)
            let oldDialog = open()
            let callsBefore = standReader.calls.count

            await apply(change, model: model)
            await settle { standReader.calls.count > callsBefore && ready(hosted) }
            #expect(standReader.calls.count > callsBefore, "der neue Standlauf ist gelaufen")
            #expect(ready(hosted), "und abgeschlossen: der Stand von jetzt ist wieder ein Fremdstand")

            // Der alte Dialog bestätigt erst jetzt: Er bot einen anderen Lauf an → eigener Stand.
            oldDialog(.automatic)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: false))
            // Ein Dialog, der nach dem Wechsel öffnet, bietet den neuen Lauf an.
            let fresh = open()
            fresh(.automatic)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: true))
            await hosted.close()
        }
    }

    @Test("Ein Dialog ohne Wechsel startet unverändert mit dem Titelstand")
    func untouchedDialogKeepsTheTitleStand() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await foreign(), for: "a")
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, standReader: standReader)
            hosted.probe.recordsOnly = true
            await settle { ready(hosted) }
            let opener = try #require(hosted.probe.openChoice)
            let dialog = opener()
            await settle()
            dialog(.automatic)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: true))
            await hosted.close()
        }
    }
}
#endif
