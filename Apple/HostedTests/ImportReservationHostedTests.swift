import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Reservierung „höchstens ein Import je Quelle" (Plan 2026-09-03 „Import-Reservierung") — die
/// Regression dazu, plus die Nebenläufigkeitsfälle aus
/// Plan §6/§3.4. `ImportFlowController` lebt in `Apple/Shared`, deshalb gehostet statt im Paket
/// (Muster `ResetStartGateHostedTests.swift`).
///
/// **Am ausgelieferten Stand ist ein zweiter Controller für dieselbe Quelle nur über zwei
/// Instanzen im selben Prozess erreichbar** — Mehrfenster ist aus (`Design.md:21`). Die Tests
/// bauen deshalb zwei `ImportFlowController`-Instanzen von Hand statt eines zweiten Fensters; die
/// Reservierung unterscheidet nicht, WIE eine zweite Instanz entsteht, nur DASS es eine ist.
@Suite @MainActor struct ImportReservationHostedTests {
    private func makeSnapshot(displayName: String = "Testquelle") -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: displayName, credentialRef: nil, createdAt: .now)
    }

    /// **Die Regression selbst.** Zwei Controller-Instanzen, dieselbe Quelle: Der zweite Start
    /// bleibt ohne Overlay, bis der erste seinen Task beendet — erst dann gelingt er.
    @Test func aSecondControllerCannotStartTheSameSourceWhileTheFirstHoldsIt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = makeSnapshot()
        let first = ImportFlowController()
        let second = ImportFlowController()

        first.start(source: source, container: container)
        #expect(first.isPresented == true)

        second.start(source: source, container: container)
        #expect(second.isPresented == false, "der zweite Controller haelt keine Reservierung dieser Quelle")

        await first.cancelInFlightWork()
        second.start(source: source, container: container)
        #expect(second.isPresented == true, "nach Freigabe durch den ersten Controller darf der zweite starten")

        await second.cancelInFlightWork()
    }

    /// Wiedereintritt (Plan §3.3): „Abbrechen, sofort erneut Aktualisieren" hält die alte
    /// Reservierung noch — der abgebrochene Task läuft kooperativ nach. Derselbe Controller
    /// (= derselbe Eigentümer) darf trotzdem sofort erneut starten.
    @Test func startingAgainAfterCancelOfTheSameSourceSucceedsImmediately() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = makeSnapshot()
        let controller = ImportFlowController()

        controller.start(source: source, container: container)
        controller.cancel()
        controller.start(source: source, container: container)

        #expect(controller.isPresented == true)
        await controller.cancelInFlightWork()
    }

    /// Freigabe auf dem Fehlerausgang (Plan §3.4): Die Quelle existiert nicht im Container, der
    /// Import endet also über `ImportError.sourceRemoved`. Danach ist die Reservierung wieder frei
    /// — sonst bliebe die Quelle für den Rest der Sitzung fälschlich gesperrt.
    @Test func reservationIsReleasedAfterTheImportEndsWithAnError() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = makeSnapshot()
        let controller = ImportFlowController()

        controller.start(source: source, container: container)
        await controller.cancelInFlightWork()

        #expect(SourceImportReservations.shared.isReserved(sourceID: source.id) == false)
    }

    /// Reset-Tür vor Reservierung (Plan §3.2): Ein laufender Reset lehnt schon an der ersten Tür
    /// ab — die Reservierung wird dabei erst gar nicht genommen.
    @Test func resetGateBlocksBeforeAnyReservationIsTaken() throws {
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = makeSnapshot()
        let controller = ImportFlowController()

        ActivityQuiesce.$current.withValue(gate) {
            controller.start(source: source, container: container)
        }

        #expect(controller.isPresented == false)
        #expect(SourceImportReservations.shared.isReserved(sourceID: source.id) == false)
    }

    /// Warteschlange (Plan §3.2, W6-Muster): Der Test hält selbst die Reservierung der ZWEITEN von
    /// drei Quellen. Die erste und die dritte existieren nicht im Container und enden deshalb
    /// schnell über `sourceRemoved`, ohne Netzzugriff — deterministisch genug für einen kurzen,
    /// begrenzten Leerlauf statt eines Pollings. Erwartung: Die zweite Quelle landet als Fehlschlag
    /// in der Bilanz, die Reihe läuft bis zur dritten Quelle weiter (`isReserved` für sie danach
    /// wieder `false`, nicht mehr `true`).
    @Test func aQueueSkipsASourceReservedByAnotherOwnerAndKeepsGoing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let first = makeSnapshot(displayName: "Erste")
        let second = makeSnapshot(displayName: "Zweite")
        let third = makeSnapshot(displayName: "Dritte")
        let foreignOwner = UUID()
        let heldBySomeoneElse = try #require(
            SourceImportReservations.shared.reserve(sourceID: second.id, owner: foreignOwner)
        )

        let controller = ImportFlowController()
        controller.start(sources: [first, second, third], container: container)

        // Zwei sequenzielle sourceRemoved-Fehlschläge (Erste, dann Dritte) plus die dazwischen
        // synchron entschiedene Ablehnung der Zweiten — keiner davon braucht Netz, aber jeder
        // hängt an ein paar Aktor-Hops (Heil-Koordinator, SwiftData-Existenzprüfung). Großzügig
        // bemessen statt gepollt (Muster `PosterFallbackChainHostedTests.swift:269`).
        try await Task.sleep(for: .seconds(1))

        #expect(controller.phase == .queueSummary(ImportQueueSummary(
            succeededCount: 0,
            total: 1,
            failures: [ImportQueueFailure(
                displayName: "Zweite",
                reason: String(localized: "Der Import ist fehlgeschlagen.")
            )],
            partialFailures: []
        )))
        #expect(SourceImportReservations.shared.isReserved(sourceID: third.id) == false)

        SourceImportReservations.shared.release(heldBySomeoneElse)
    }
}
