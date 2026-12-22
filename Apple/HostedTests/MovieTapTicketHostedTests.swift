import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Tipp-Start der Filmseite, Teil 2** (B-908 P4d-1): bereiter Fortsetzen-/Neustart-Weg, Titelstand (HF11, TV3)
/// und das Startticket (A1): Ein Tipp startet nur unter dem Besuch, dem Stempel und dem Standlauf seiner Entstehung.
@Suite(.serialized) @MainActor struct MovieTapTicketHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    // MARK: - Bereiter Weg bleibt

    @Test("Der bereite Fortsetzen- und Neustart-Weg bleibt erhalten", arguments: MovieTapWiring.allCases)
    func readyResumeAndRestartPathsStayIntact(wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await tapSnapshot(2_400))
            let hosted = try tapPage(script, wiring: wiring)
            await settle { tapReady(hosted) }
            #expect(hosted.probe.starts.last?.requiresChoice == true)
            try pressTap(hosted)
            #expect(hosted.probe.opened.map(\.policy) == [.automatic], "Fortsetzen: automatisch")
            let restart = try #require(hosted.probe.play)
            restart(.fromStart)
            #expect(hosted.probe.opened.map(\.policy) == [.automatic, .fromStart], "Neu starten: von vorn")
            await hosted.close()
        }
    }

    // MARK: - HF11, TV3: Titelstand

    @Test("HF11 Titelstand angehalten: der Tipp startet nicht, danach mit Titelstand")
    func hf11TitelstandAngehaltenTippStartetNicht() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await tapForeign(), for: "a")
            standReader.holdNext(1)
            let script = MovieProgressScript()
            let hosted = try tapPage(script, standReader: standReader)
            // Erst die quittierte Übernahme des eigenen Standes und der gestartete Titelstandleser, dann der Druck.
            await settle { standReader.calls.count == 1 && hosted.probe.progressWrites.contains(where: \.accepted) }
            #expect(hosted.probe.progressWrites.contains { $0.accepted }, "der eigene Fortschritt ist übernommen")
            #expect(!tapReady(hosted), "Eigener Fortschritt aufgelöst, Titelstand liest: Knopf gedimmt")
            let reserved = hosted.probe.reservations.count
            try pressTap(hosted)
            #expect(hosted.probe.tapCount == 1, "der Druck ist quittiert")
            #expect(hosted.probe.reservations.count == reserved, "kein Nachholen: keine neue Anforderung")
            #expect(hosted.probe.opened.isEmpty, "TV3: kein Start, bis der Titelstand da ist")
            standReader.release()
            await settle { tapReady(hosted) }
            try pressTap(hosted)
            #expect(hosted.probe.opened.last == .init(streamID: "a", policy: .automatic, titleResume: true))
            await hosted.close()
        }
    }

    @Test("HF11 Tipp bei offenem Fortschritt und lesendem Titelstand: Übernahme ja, Start nein")
    func hf11TippBeiOffenemFortschrittUndLesendemTitelstand() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await tapForeign(), for: "a")
            standReader.holdNext(1)
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, standReader: standReader)
            await settle { script.heldCalls == [1] && standReader.calls.count == 1 }
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "der Titelstand liest noch: kein Start")
            #expect(hosted.probe.progressWrites.last?.accepted == true, "der Fortschritt wurde übernommen")
            standReader.release()
            await settle { tapReady(hosted) }
            #expect(hosted.probe.opened.isEmpty, "nach dem Eintreffen des Standes startet nichts von allein")
            script.release(call: 1)
            await hosted.close()
        }
    }

    // MARK: - A1: Startticket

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
        "A1 Tipp angehalten, Sperr-, Katalog- oder Torwechsel, neuer Stand vollständig erledigt, alter Tipp freigegeben: kein Start",
        arguments: Change.allCases
    )
    func a1AlterTippStartetNichtUnterNeuemStand(change: Change) async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            let standReader = DetailVersionStandReader()
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, standReader: standReader, model: model)
            await settle { script.heldCalls == [1] && hosted.probe.standRunEnds >= 1 }
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            let callsBefore = standReader.calls.count
            let endsBefore = hosted.probe.standRunEnds
            await apply(change, model: model)
            await settle { standReader.calls.count > callsBefore && hosted.probe.standRunEnds > endsBefore }
            #expect(standReader.calls.count > callsBefore, "der neue Standlauf ist gelaufen")
            #expect(hosted.probe.standRunEnds > endsBefore, "und abgeschlossen")
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1)
            #expect(hosted.probe.opened.isEmpty, "der alte Tipp startet unter dem neuen Stand nicht")
            // Die Lesung des alten Tipps ist unter der alten Freigabe nicht übernommen: Ein neuer Tipp holt sie unter dem
            // neuen Stand nach und startet dann.
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.ends == 2 }
            #expect(hosted.probe.tapGate.ends == 2)
            #expect(hosted.probe.opened.count == 1, "ein neuer Tipp unter dem neuen Stand startet")
            script.release(call: 1)
            await hosted.close()
        }
    }
}
#endif
