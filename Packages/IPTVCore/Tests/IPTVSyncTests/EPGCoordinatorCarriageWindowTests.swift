import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 9, Grenzliste G-22: Zwischen dem Schein und der gemerkten Epoche der Art darf ein Hintergrundwechsel
/// nie einen ungetragenen Lauf hinterlassen, der den Abbruch überlebt.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorCarriageWindowTests {
    @Test func aBackgroundBetweenLeaseAndAdmissionNeverLeavesAnUncarriedRun() async throws {
        let harness = try await CarriageHarness()
        let (carrier, coordinator, log, first) = (harness.carrier, harness.coordinator, harness.log, harness.first)
        // Die Anmeldung beim System dauert (XPC): Genau darin geht die App in den Hintergrund, ohne dass ein Träger angehängt ist.
        carrier.install(EPGSyncCarrier.Hooks(
            submit: { id in
                log.add("submit:\(id)")
                carrier.appPhaseChanged(isBackground: true)
                return true
            },
            complete: { id, success in log.add("complete:\(id):\(success)") },
            publish: { _, display in log.show(display) },
            raiseEpochs: { coordinator.markBackground(ending: $0) },
            notifyBackground: { _ in await coordinator.applyBackgroundFloors() }
        ))

        let result = await carrier.carry(
            epoch: { coordinator.admissionEpoch(carried: true) },
            work: { since in await coordinator.syncNow(first, since: since, carried: true) }
        ) ?? nil

        #expect(result == nil, "der Wunsch wird nicht mehr zugelassen")
        #expect(harness.recorder.downloads.isEmpty, "kein Abruf beginnt")
        #expect(await coordinator.queueSnapshot().running == nil, "kein Lauf überlebt den Abbruch")
        #expect(await harness.idle())
        #expect(carrier.snapshot().leases == 0)
    }
}
