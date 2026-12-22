import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Tipp-Start der Filmseite, Teil 1** (B-908 P4d-1, Plan §27.3/§27.8, Korrekturen A1/A6): `primaryTapped()` ist der
/// Weg, den auf dem Apple TV der Tipp auf „Abspielen“ nimmt; hier läuft er über die Prüfnaht (`primaryTap`) in der echten
/// Seite. Ein Tipp bei offenem Fortschritt holt ihn über **dieselbe** Schreibstelle nach und startet nur, wenn seine
/// Anforderung die jüngste ist: HF7 bis HF10, HF12, HF13 und A→B→A.
@Suite(.serialized) @MainActor struct MovieTapHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    // MARK: - HF7 bis HF9: Tipp bei offenem Fortschritt

    @Test("HF7 Tipp bei offenem Fortschritt ohne Fortsetzpunkt: genau ein Start automatisch", arguments: MovieTapWiring.allCases)
    func hf7TippOhneFortsetzpunktStartetGenauEinmal(wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, wiring: wiring)
            await settle { script.heldCalls == [1] }
            #expect(script.heldCalls == [1], "der Ladelauf hängt an seiner Fortschrittslesung")
            #expect(!tapReady(hosted), "Fortschritt offen: Knopf nicht bereit")
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.map(\.streamID) == ["a"])
            #expect(hosted.probe.opened.map(\.policy) == [.automatic], "genau ein Start, automatisch")
            let writesBefore = hosted.probe.progressWrites.count
            script.release(call: 1)
            await settle { hosted.probe.progressWrites.count > writesBefore }
            #expect(hosted.probe.progressWrites.last?.accepted == false, "die überholte Lesung des Ladelaufs ist verworfen")
            #expect(hosted.probe.opened.count == 1, "die überholte Lesung des Ladelaufs startet nichts")
            await hosted.close()
        }
    }

    @Test("HF8 Tipp bei offenem Fortschritt mit Fortsetzpunkt: kein Start, die Wahl ist sichtbar", arguments: MovieTapWiring.allCases)
    func hf8TippMitFortsetzpunktStartetNichtUndZeigtDieWahl(wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.set(try await tapSnapshot(2_400), call: 2)
            script.hold(call: 1)
            let hosted = try tapPage(script, wiring: wiring)
            await settle { script.heldCalls == [1] }
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "kein stiller Start von vorn")
            let start = try #require(hosted.probe.starts.last)
            #expect(start.enabled && start.requiresChoice && start.remaining == 3_600, "Fortsetzen und Neu starten stehen bereit")
            script.release(call: 1)
            await hosted.close()
        }
    }

    @Test("HF9 Doppeltipp: ein Task, ein Start", arguments: MovieTapWiring.allCases)
    func hf9DoppeltippStartetEinmal(wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, wiring: wiring)
            await settle { script.heldCalls == [1] }
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            let reservedBefore = hosted.probe.reservations.count
            try pressTap(hosted)
            #expect(hosted.probe.reservations.count == reservedBefore, "der zweite Tipp reserviert keine Anforderung")
            #expect(hosted.probe.tapGate.heldCount == 1, "und legt keinen zweiten Task an")
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 && hosted.probe.opened.count == 1 }
            #expect(hosted.probe.opened.count == 1, "genau ein Start")
            #expect(hosted.probe.progressWrites.last?.accepted == true)
            script.release(call: 1)
            await hosted.close()
        }
    }

    // MARK: - HF10, HF12: Neuladen und Wechsel

    @Test("HF10 Tipp-Task startet erst nach dem Neuladen: kein Start", arguments: MovieTapWiring.allCases)
    func hf10TippTaskNachNeuladenStartetNicht(wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, wiring: wiring)
            await settle { script.heldCalls == [1] }
            let reload = try #require(hosted.probe.reload)
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            script.hold(call: 2)
            reload()
            await settle { script.heldCalls == [1, 2] }
            #expect(script.heldCalls == [1, 2], "der neue Ladelauf hängt an seiner Lesung")
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "der Tipp unter der überholten Anforderung startet nicht")
            #expect(hosted.probe.progressWrites.last?.accepted == false)
            script.release(call: 1)
            script.release(call: 2)
            await settle { tapReady(hosted) }
            try pressTap(hosted)
            #expect(hosted.probe.opened.count == 1, "ein neuer Tipp auf den bereiten Knopf startet")
            await hosted.close()
        }
    }

    @Test("HF13 Ein überholter Tipp startet nicht, auch wenn eine jüngere Anforderung den Knopf bereit gemacht hat")
    func hf13UeberholterTippStartetNichtObwohlDerKnopfBereitIst() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script)
            await settle { script.heldCalls == [1] }
            let dismissed = try #require(hosted.probe.playerDismissed)
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            dismissed()   // die jüngere Anforderung: Die Rückkehr macht den Knopf bereit
            await settle { hosted.probe.returnGate.ends == 1 && tapReady(hosted) }
            #expect(tapReady(hosted), "die Rückkehr hat den Fortschritt übernommen")
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.progressWrites.last?.accepted == false, "die Lesung des Tipps ist überholt")
            #expect(hosted.probe.opened.isEmpty, "die Übernahme des Tipps ist nicht gelungen: kein Start")
            script.release(call: 1)
            await hosted.close()
        }
    }

    @Test("HF12 Tipp auf A, dann Wechsel auf B: kein Player")
    func hf12TippAufADannWechselAufBOeffnetKeinenPlayer() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script)
            await settle { script.heldCalls == [1] && shownID(hosted) == "a" }
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            let (toB, chooseB) = try #require(choice(hosted, "b"))
            chooseB(toB)
            await settle { shownID(hosted) == "b" }
            let readsBefore = script.calls
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "der Tipp des ersetzten Besuchs öffnet keinen Player")
            #expect(script.calls == readsBefore, "und liest nicht mehr")
            script.release(call: 1)
            await hosted.close()
        }
    }

    @Test("A→B→A: alter Tipp und alte Rückkehr wirken nicht, ein neuer Tipp startet")
    func aBAAlterTippUndAlteRueckkehrWirkenNicht() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script)
            await settle { script.heldCalls == [1] && shownID(hosted) == "a" }
            let dismissed = try #require(hosted.probe.playerDismissed)
            hosted.probe.tapGate.holds = true
            hosted.probe.returnGate.holds = true
            try pressTap(hosted)
            dismissed()
            await settle { hosted.probe.tapGate.heldCount == 1 && hosted.probe.returnGate.heldCount == 1 }
            #expect(hosted.probe.tapGate.heldCount == 1 && hosted.probe.returnGate.heldCount == 1)
            let (toB, chooseB) = try #require(choice(hosted, "b"))
            chooseB(toB)
            await settle { shownID(hosted) == "b" }
            let (toA, chooseA) = try #require(choice(hosted, "a"))
            chooseA(toA)
            await settle { shownID(hosted) == "a" && tapReady(hosted) }
            let readsBefore = script.calls
            let writesBefore = hosted.probe.progressWrites.count
            hosted.probe.tapGate.release()
            hosted.probe.returnGate.release()
            await settle { hosted.probe.tapGate.ends == 1 && hosted.probe.returnGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1 && hosted.probe.returnGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "der alte Tipp öffnet keinen Player")
            #expect(script.calls == readsBefore && hosted.probe.progressWrites.count == writesBefore, "keine Lesung, kein Schreiben")
            try pressTap(hosted)
            #expect(hosted.probe.opened.map(\.streamID) == ["a"], "ein neuer Tipp auf die neue Seite startet")
            script.release(call: 1)
            await hosted.close()
        }
    }
}
#endif
