import Foundation
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Filmseite mit Fassungswahl, Teil 2** (B-908 P4a-2, Plan §24.11 B3, B5, B6): veraltete Menüs, Debug-Lese-Tor, Betriebsart und Hülle, gesperrte Fassung. Ein **alter** Tipp-Weg der Prüfnaht entspricht einem noch offenen Menü.
@Suite(.serialized) @MainActor struct DetailVersionStaleMenuHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    // MARK: - H10 und B3: veraltete Menüs

    @Test func h10TippAusVeraltetemMenuNachKatalogwechselWechseltNicht() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model)
            await settle { shownID(hosted) == "a" }
            let (pick, stale) = try #require(choice(hosted, "b"))
            // Rückkehr vor `begin`: Der Stempel ändert sich, die Ersatz-Task läuft noch nicht (kein `await` dazwischen).
            model.noteCatalogChanged()
            stale(pick)
            await settle { reader.calls.count >= 2 }
            await settle()
            #expect(!reader.calls.contains("b"), "kein Wechsel aus dem alten Menü")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    @Test func b3GleicherKandidatImErsatzdeckGiltFuerDasAlteMenuNicht() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model)
            await settle { shownID(hosted) == "a" }
            let (pick, stale) = try #require(choice(hosted, "b"))
            model.noteCatalogChanged()
            await settle { hosted.probe.frames.last?.presentation?.token.run == 2 }
            #expect(hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "b"], "b steht im Ersatzdeck")
            stale(pick)
            await settle()
            #expect(!reader.calls.contains("b"), "Lauf und Stempel des alten Menüs stimmen nicht mehr")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    @Test func b3AZuBZuAEntwertetDasErsteMenu() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (toB, menuOnA) = try #require(choice(hosted, "b"))
            menuOnA(toB)
            await settle { shownID(hosted) == "b" }
            let (toA, menuOnB) = try #require(choice(hosted, "a"))
            menuOnB(toA)
            await settle { shownID(hosted) == "a" && hosted.probe.frames.last?.presentation?.token.visit == 2 }
            #expect(hosted.probe.frames.last?.presentation?.token.visit == 2)
            let callsBefore = reader.calls.count
            menuOnA(toB)   // das erste Menü, gleicher Stream, gleiche Fassung A
            await settle()
            #expect(reader.calls.count == callsBefore, "kein neuer Wechsel")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    // MARK: - B5: Debug-Lese-Tor

    @Test func b5TorSchliesstSichtbarerKnopfUndOffenesMenuSindSofortWeg() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (pick, openMenu) = try #require(choice(hosted, "b"))
            TitleGroupingReadGate.setDebugOverride(false)
            await settle { !versionShown(hosted) }
            #expect(!versionShown(hosted), "Der Knopf (und damit das offene Menü) verschwindet")
            #expect(hosted.probe.frames.last?.presentation == nil, "sichtbare und vorgelesene Titel: keine Darstellung mehr")
            openMenu(pick)
            await settle()
            #expect(!reader.calls.contains("b"), "Der Tipp ist an das Tor gebunden")
            await hosted.close()
        }
    }

    // MARK: - H12, H13, B6: Betriebsart, Hülle

    @Test func h12SchalterAusBeimOeffnenBleibtDieSeiteOhneKnopf() async throws {
        try await withDebugGate(true) {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, visit: nil)   // Betriebsart aus den echten Schaltern beim Erzeugen
            TitleGroupingUserSetting.setEnabled(true)   // später wieder an: wirkt erst beim nächsten Öffnen
            await settle()
            #expect(reader.calls.isEmpty, "eingefroren aus: nie gelesen")
            #expect(!versionShown(hosted))
            #expect(hosted.sink.frames["detail.actions"] != nil, "Aus-Zweig: die Basisseite")
            // Neu geöffnet (neue Hülle): jetzt an.
            let reopened = try host(reader: reader, visit: nil)
            await settle { versionShown(reopened) }
            #expect(versionShown(reopened))
            await hosted.close()
            await reopened.close()
        }
    }

    @Test func h13HuelleFuerAnderenEinstiegWiederverwendetUebernimmtDieWahlNicht() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b", "x"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (toB, choose) = try #require(choice(hosted, "b"))
            choose(toB)
            await settle { shownID(hosted) == "b" }
            hosted.navigator.snapshot = row("x")
            await settle { reader.calls.last == "x" }
            #expect(reader.calls.last == "x", "Die Seite zeigt den neuen Einstieg, nicht die alte Wahl B")
            await settle { shownID(hosted) == "x" }
            #expect(shownID(hosted) == "x")
            await hosted.close()
        }
    }

    /// Ein aufbewahrter Tipp von A wirkt nach A→X nirgends — weder bei X ohne eigene Wahl noch bei X
    /// mit eigener Wahl — und die Rückkehr zu A zeigt A, nicht B.
    @Test func h13AufbewahrterTippVonAWirktNachAZuXNicht() async throws {
        try await withDebugGate(true) {
            for xHasOwnChoice in [false, true] {
                let reader = DetailVersionDeckReader()
                provide(reader, ids: ["a", "b", "x", "y"])
                reader.set(deck(["x", "y"], entry: "x"), for: "x")
                reader.set(deck(["x", "y"], entry: "y"), for: "y")
                let hosted = try host(reader: reader)
                await settle { shownID(hosted) == "a" }
                let (toB, staleOnA) = try #require(choice(hosted, "b"))   // das Menü von A bleibt „offen“
                hosted.navigator.snapshot = row("x")
                await settle { shownID(hosted) == "x" }
                if xHasOwnChoice {
                    let (toY, chooseOnX) = try #require(choice(hosted, "y"))
                    chooseOnX(toY)
                    await settle { shownID(hosted) == "y" }
                }
                let expected = xHasOwnChoice ? "y" : "x"
                staleOnA(toB)
                await settle()
                #expect(!reader.calls.contains("b"), "der alte Tipp schreibt nichts (eigene Wahl: \(xHasOwnChoice))")
                #expect(shownID(hosted) == expected)
                hosted.navigator.snapshot = row("a")
                await settle { reader.calls.last == "a" && shownID(hosted) == "a" }
                #expect(shownID(hosted) == "a", "Rückkehr zu A zeigt A, nicht B")
                #expect(!reader.calls.contains("b"))
                await hosted.close()
            }
        }
    }

    /// Das Tor schließt bei angehaltenem Leser vor dem nächsten `begin`: Der Rücklauf speichert nichts.
    @Test func b5AngehaltenerLeserSpeichertNachSchliessenDesToresNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            reader.holdNext(1)
            let hosted = try host(reader: reader)
            await settle { reader.calls.count == 1 }
            TitleGroupingReadGate.setDebugOverride(false)
            await settle()
            reader.release()
            await settle()
            #expect(hosted.probe.frames.allSatisfy { $0.presentation == nil }, "kein Deck aus dem Lauf vor dem Schließen")
            TitleGroupingReadGate.setDebugOverride(true)
            await settle { shownID(hosted) == "a" }
            let first = hosted.probe.frames.compactMap(\.presentation).first
            #expect(first?.token.run ?? 0 >= 2, "erst ein Lauf nach dem Umschalten füllt das Fach")
            await hosted.close()
        }
    }

    /// Ein alter Tipp nach zu→auf vor dem Ersatzlauf wird abgelehnt, auch mit demselben Kandidaten im
    /// Ersatzdeck.
    @Test func b5AlterTippNachZuNachAufVorDemBeginWirdAbgelehnt() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (toB, stale) = try #require(choice(hosted, "b"))
            TitleGroupingReadGate.setDebugOverride(false)
            await settle { !versionShown(hosted) }
            TitleGroupingReadGate.setDebugOverride(true)
            stale(toB)   // sofort, vor dem Ersatzlauf
            await settle()
            #expect(!reader.calls.contains("b"), "alter Tipp, anderer Tor-Stand")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    @Test func b6ZuruecknavigationUndWiederoeffnenBeginntBeimEinstieg() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (toB, choose) = try #require(choice(hosted, "b"))
            choose(toB)
            await settle { shownID(hosted) == "b" }
            hosted.navigator.snapshot = nil   // zurück
            await settle()
            hosted.navigator.visit = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true)
            hosted.navigator.snapshot = row("a")   // wieder geöffnet
            await settle { reader.calls.last == "a" && shownID(hosted) == "a" }
            #expect(shownID(hosted) == "a")
            #expect(hosted.probe.frames.last?.presentation?.token.visit == 0, "frischer Besuch")
            await hosted.close()
        }
    }

    @Test func b6AusZweigIstDieBasisseiteOhnePruefnahtUndOhneLeser() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let off = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: false)
            let hosted = try host(reader: reader, visit: off)
            await settle()
            #expect(reader.calls.isEmpty)
            #expect(hosted.probe.frames.isEmpty, "Die Seite baut keine Darstellung")
            #expect(!versionShown(hosted))
            #expect(hosted.sink.frames["detail.actions"] != nil)
            await hosted.close()
        }
    }

    // MARK: - H16: B inzwischen gesperrt

    @Test func h16GesperrteFassungBleibtHinterIhremNeutralenTor() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            model.appEnteredBackground()
            let targets = DetailVersionTargetLog()
            let override = ParentalGateResolveOverride { target, _, _ in
                if case .channel(let key) = target {
                    targets.add(key.streamID)
                    return key.streamID == "b" ? .locked : .allowed
                }
                return .allowed
            }
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model, override: override)
            await settle { shownID(hosted) == "a" }
            let (toB, choose) = try #require(choice(hosted, "b"))
            choose(toB)
            await settle { targets.values.contains("b") }
            await settle()
            #expect(targets.values.contains("b"), "Die Seite B steht hinter ihrem eigenen Tor")
            #expect(!reader.calls.contains("b"), "Hinter dem neutralen Tor entsteht kein Leseraufruf")
            await hosted.close()
        }
    }
}
#endif
