import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Freigabe des Inhalts und „Neu starten“** (B-908 P4d-1): Ein wartender Tipp und eine wartende
/// Rückkehr-Lesung gelten nur unter der Freigabe, unter der sie entstanden — auch ohne Fassungswahl und ohne Ersatzlesung.
/// „Neu starten“ beachtet dieselbe Bereitschaft wie der Hauptknopf.
@Suite(.serialized) @MainActor struct MovieTapReleaseHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    enum Change: CaseIterable, CustomTestStringConvertible {
        case lockRevision, catalogEpoch
        var testDescription: String { String(describing: self) }
    }

    private func apply(_ change: Change, model: ParentalControlModel) async {
        switch change {
        case .lockRevision: _ = await model.setUpPINForVersionTests("1234")
        case .catalogEpoch: model.noteCatalogChanged()
        }
    }

    private func model() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        return model
    }

    @Test(
        "Freigabe: Tipp angehalten, Sperr- oder Katalogänderung ohne Ersatzlesung, freigegeben, Ende quittiert: keine Präsentation; neuer Tipp startet",
        arguments: Change.allCases, MovieTapWiring.allCases
    )
    func waitingTapIsInvalidatedByAChangeOfTheRelease(change: Change, wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let model = await model()
            let script = MovieProgressScript()
            script.hold(call: 1)
            let hosted = try tapPage(script, wiring: wiring, model: model)
            await settle { script.heldCalls == [1] }
            hosted.probe.tapGate.holds = true
            try pressTap(hosted)
            await settle { hosted.probe.tapGate.heldCount == 1 }
            #expect(hosted.probe.tapGate.heldCount == 1, "der Tipp wartet an seinem Anfang")
            let reads = script.calls
            await apply(change, model: model)
            hosted.probe.tapGate.release()
            await settle { hosted.probe.tapGate.ends == 1 }
            #expect(hosted.probe.tapGate.ends == 1, "das Ende des Tipp-Tasks ist quittiert")
            #expect(script.calls == reads + 1, "gelesen hat der Tipp, ersetzt wurde nichts")
            #expect(hosted.probe.progressWrites.last?.accepted == false, "die Lesung schreibt unter der alten Freigabe nicht")
            #expect(hosted.probe.opened.isEmpty, "null Präsentationen")
            // Gegenprobe: unter der jetzigen Freigabe startet ein neuer Tipp.
            try pressTap(hosted)
            await settle { hosted.probe.opened.count == 1 }
            #expect(hosted.probe.opened.map(\.policy) == [.automatic], "nach erneuter Freigabe startet der Tipp")
            script.release(call: 1)
            await hosted.close()
        }
    }

    @Test(
        "Freigabe: Rückkehr-Lesung unter geänderter Freigabe schreibt nicht; eine neue Rückkehr schon",
        arguments: Change.allCases, MovieTapWiring.allCases
    )
    func waitingReturnReadIsInvalidatedByAChangeOfTheRelease(change: Change, wiring: MovieTapWiring) async throws {
        try await withDebugGate(true) {
            let model = await model()
            let script = MovieProgressScript()
            script.setDefault(try await tapSnapshot(600))
            let hosted = try tapPage(script, wiring: wiring, model: model)
            await settle { hosted.probe.starts.last?.remaining == 5_400 && hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            let base = script.calls
            script.set(try await tapSnapshot(3_000), call: base + 1)
            script.set(try await tapSnapshot(1_000), call: base + 2)
            hosted.probe.returnGate.holds = true
            dismissed()
            await settle { hosted.probe.returnGate.heldCount == 1 }
            await apply(change, model: model)
            hosted.probe.returnGate.release()
            await settle { hosted.probe.returnGate.ends == 1 }
            #expect(hosted.probe.returnGate.ends == 1)
            #expect(hosted.probe.progressWrites.last?.accepted == false, "die Lesung schreibt unter der alten Freigabe nicht")
            #expect(hosted.probe.starts.last?.remaining == 5_400, "der Stand bleibt der alte")
            // Gegenprobe: Die Rückkehr unter der jetzigen Freigabe schreibt.
            dismissed()
            await settle { hosted.probe.returnGate.ends == 2 }
            #expect(hosted.probe.progressWrites.last?.accepted == true)
            await settle { hosted.probe.starts.last?.remaining == 5_000 }
            #expect(hosted.probe.starts.last?.remaining == 5_000, "der neue Stand gilt")
            await hosted.close()
        }
    }

    // MARK: - „Neu starten“ unter TV3

    @Test("Neu starten und Abspielen starten nicht, solange der Titelstand liest; danach beide")
    func restartAndPrimaryWaitForTheTitleStand() async throws {
        try await withDebugGate(true) {
            let standReader = DetailVersionStandReader()
            standReader.set(try await tapForeign(), for: "a")
            standReader.holdNext(1)
            let script = MovieProgressScript()
            script.setDefault(try await tapSnapshot(2_400))
            let hosted = try tapPage(script, standReader: standReader)
            await settle { standReader.calls.count == 1 && hosted.probe.progressWrites.contains(where: \.accepted) }
            #expect(hosted.probe.starts.last?.requiresChoice == true, "eigener Fortsetzpunkt: Neu starten steht da")
            #expect(!tapReady(hosted), "Titelstand liest: gedimmt")
            let restart = try #require(hosted.probe.restartTap)
            let reserved = hosted.probe.reservations.count
            restart()
            try pressTap(hosted)
            #expect(hosted.probe.tapCount == 2, "beide Drücke sind quittiert")
            #expect(hosted.probe.opened.isEmpty, "beide Knöpfe starten nicht")
            #expect(hosted.probe.reservations.count == reserved, "und holen nichts nach")
            standReader.release()
            await settle { tapReady(hosted) }
            try pressTap(hosted)
            restart()
            #expect(hosted.probe.opened.map(\.policy) == [.automatic, .fromStart], "danach starten beide")
            await hosted.close()
        }
    }
}
#endif
