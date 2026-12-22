import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-1 (Plan §28.8 HM3 bis HM8, §28.17 A3): „Merken beim Wiedergabestart“ (S-M2). Reine Tabelle der Prüfung,
/// die Meldebedingung des Players und die Filmseite mit der Prüfnaht `began` (sie ruft, wie der Player, den Rückruf).
@Suite(.serialized) @MainActor struct PlaybackMemoHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Hält die abgefangenen Aufrufe samt Zeitpunkt.
    @MainActor final class Catch {
        var calls: [MemoCall] = []
        /// Der Serienschlüssel des ersten Aufrufs (M3U-Anker).
        var firstSeriesKey: String? {
            if case .series(let key, _)? = calls.first?.anchor { return key }
            return nil
        }
        var seam: VersionRemember { { [self] _, scope, anchor, at, _ in calls.append(MemoCall(scope: scope, anchor: anchor, at: at)) } }
    }

    // MARK: Reine Prüfung

    private func release(_ revision: Int = 0, gate: Int = 0, state: ParentalContentGate = .open) -> PlaybackMemoRelease {
        PlaybackMemoRelease(
            stamp: TitleDeckStamp(
                entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: revision, catalogEpoch: 0, gateGeneration: gate
            ),
            gate: state
        )
    }

    @Test func tabelleDerPruefung() {
        let id = UUID()
        let claim = PlaybackMemoClaim(presentation: id, startItemID: "s", visit: 1, release: release(), chosenAt: Date())
        func decide(
            claim: PlaybackMemoClaim? = nil, memo: UUID? = nil, item: String = "s", visit: Bool = true,
            release now: PlaybackMemoRelease? = nil, deck: Bool = true, gate: Bool = true, noClaim: Bool = false
        ) -> PlaybackMemoRouting.Decision {
            PlaybackMemoRouting.decide(
                claim: noClaim ? nil : (claim ?? self.claimValue(claim: id)),
                facts: .init(
                    memoID: memo ?? id, itemID: item, visitIsCurrent: visit, release: now ?? release(),
                    deckHoldsShown: deck, gateOpen: gate
                )
            )
        }
        _ = claim
        #expect(decide() == .remember)
        #expect(decide(noClaim: true) == .ignore, "verbraucht oder nie gehabt")
        #expect(decide(memo: UUID()) == .ignore, "fremde oder ersetzte Präsentation")
        #expect(decide(item: "andere") == .ignore, "erste Meldung erst nach Folgenwechsel: nicht die Startfolge, Anspruch bleibt")
        #expect(decide(visit: false) == .drop, "HM4: Besuch ersetzt")
        #expect(decide(release: release(1)) == .drop, "HM5: Sperr- oder Katalogwechsel")
        #expect(decide(release: release(gate: 1)) == .drop, "Tor-Generation")
        #expect(decide(release: release(state: .lookup)) == .drop, "Zustand des Jugendschutz-Tors")
        #expect(decide(deck: false) == .drop, "HM6: eine Fassung, kein Deck, Fassung nicht im Deck")
        #expect(decide(gate: false) == .drop, "Lese-Tor zu")
    }

    private func claimValue(claim id: UUID) -> PlaybackMemoClaim {
        PlaybackMemoClaim(presentation: id, startItemID: "s", visit: 1, release: release(), chosenAt: Date())
    }

    @Test func abgedecktOhneBeobachterOderVorDemBeginnMeldetDerPlayerNichts() {
        #expect(PlaybackBeganReport.mayReport(generation: 1, isCovered: false, hasObserver: true))
        #expect(!PlaybackBeganReport.mayReport(generation: 1, isCovered: true, hasObserver: true), "abgedeckt")
        #expect(!PlaybackBeganReport.mayReport(generation: 0, isCovered: false, hasObserver: true), "noch kein Beginn")
        #expect(!PlaybackBeganReport.mayReport(generation: 1, isCovered: false, hasObserver: false), "Vorgabe nil: kein neuer Weg (HM7)")
    }

    // MARK: Die Filmseite

    private func openRecording(
        _ caught: Catch, ids: [String] = ["a", "b"], model: ParentalControlModel? = nil,
        visit: DetailVersionVisit? = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true)
    ) async throws -> DetailVersionHosted {
        let reader = DetailVersionDeckReader()
        provide(reader, ids: ids)
        let hosted = try host(reader: reader, visit: visit, model: model, remember: caught.seam)
        hosted.probe.recordsOnly = true
        await settle { hosted.probe.play != nil }
        return hosted
    }

    private func start(_ hosted: DetailVersionHosted) async throws -> (PlayableItem?) -> Void {
        let press = try #require(hosted.probe.play)
        press(.automatic)
        return try #require(hosted.probe.began)
    }

    @Test func hm3ErsterGemeldeterBeginnMerktFassungMitTippZeitpunkt() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught)
            await settle { shownID(hosted) == "a" }
            let before = Date()
            let began = try await start(hosted)
            #expect(caught.calls.isEmpty, "der Tipp allein merkt nichts")
            began(nil)
            #expect(caught.calls.count == 1)
            let call = try #require(caught.calls.first)
            #expect(call.anchor == .stream("a") && call.scope.titleKey == "t:1")
            #expect(call.at >= before && call.at <= Date(), "chosenAt ist der Tipp-Zeitpunkt")
            began(nil)
            #expect(caught.calls.count == 1, "einmaliger Verbrauch")
            await hosted.close()
        }
    }

    @Test func hm4EinBesuchDerErsetztWurdeMerktNichts() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught)
            await settle { shownID(hosted) == "a" }
            let began = try await start(hosted)
            let (pick, menu) = try #require(choice(hosted, "b")) // Wechsel der Fassung: neuer Besuch
            menu(pick)
            await settle { shownID(hosted) == "b" }
            began(nil)
            #expect(caught.calls.count == 1 && caught.calls.first?.anchor == .stream("b"), "nur die Wahl, nicht der alte Start")
            await hosted.close()
        }
    }

    @Test func hm5SperrwechselWaehrendDesStartsMerktNichts() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let hosted = try await openRecording(caught, model: model)
            await settle { shownID(hosted) == "a" }
            let began = try await start(hosted)
            model.noteCatalogChanged()
            began(nil)
            #expect(caught.calls.isEmpty)
            await hosted.close()
        }
    }

    @Test func hm6EineFassungMerktNichts() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught, ids: ["a"])
            await settle()
            let began = try await start(hosted)
            began(nil)
            #expect(caught.calls.isEmpty)
            await hosted.close()
        }
    }

    @Test func hm7SeiteOhneFassungswahlNullAufrufe() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught, visit: DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: false))
            let press = try #require(hosted.probe.play)
            press(.automatic)
            #expect(hosted.probe.began == nil, "kein Anspruch, kein Rückruf, kein neuer Code")
            #expect(caught.calls.isEmpty)
            await hosted.close()
        }
    }

    @Test func hm8NeustartDerselbenSeiteDerAlteRueckrufMerktNichtDerNeueGenauEinmal() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught)
            await settle { shownID(hosted) == "a" }
            let first = try await start(hosted)       // erster Start, dann geschlossen und neu gestartet (auch Retry)
            let second = try await start(hosted)
            first(nil)
            #expect(caught.calls.isEmpty, "die ersetzte Präsentation merkt nichts")
            second(nil)
            second(nil)
            #expect(caught.calls.count == 1)
            await hosted.close()
        }
    }

    @Test func nichtDieStartfolgeVerbrauchtDenAnspruchNicht() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let hosted = try await openRecording(caught)
            await settle { shownID(hosted) == "a" }
            let began = try await start(hosted)
            began(PlayableItem(channelSnapshot: row("b"), title: "andere Folge"))
            #expect(caught.calls.isEmpty, "die erste Meldung betrifft nicht den Startinhalt")
            began(nil)
            #expect(caught.calls.count == 1, "der Start selbst merkt danach noch")
            await hosted.close()
        }
    }
}

struct MemoCall {
    let scope: TitleVersionLookup.Scope
    let anchor: FavoriteAnchor
    let at: Date
}
#endif
