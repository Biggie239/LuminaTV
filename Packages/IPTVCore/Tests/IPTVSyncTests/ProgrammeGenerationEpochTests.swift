import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// **Die Veröffentlichungsepoche und der Wächter der Verbraucher** (B-905 PR 5d, Plan §23.6, V-18, V-02).
@Suite struct ProgrammeGenerationEpochTests {
    /// V-18: Die Epoche steigt, bevor irgendein Abonnent das Ereignis sieht.
    @Test func theEpochRisesBeforeAnySubscriberSeesTheEvent() async throws {
        let scope = UUID()
        let stream = ProgrammeGenerationEvents.events()
        let before = ProgrammeGenerationEvents.epoch
        ProgrammeGenerationEvents.$currentScope.withValue(scope) { ProgrammeGenerationEvents.post(sourceID: UUID()) }
        // Der Abonnent läuft erst jetzt: Zum Zeitpunkt, an dem er das Ereignis sieht, ist es längst gezählt.
        var seenEpoch: UInt64?
        for await event in stream where event.scope == scope {
            seenEpoch = ProgrammeGenerationEvents.epoch
            break
        }
        let seen = try #require(seenEpoch)
        #expect(seen > before)
    }

    /// Auch ohne jede Zustellung (kein Abonnent) steigt die Epoche mit jedem Ereignis.
    @Test func everyPostedEventCountsEvenWithoutSubscribers() {
        let before = ProgrammeGenerationEvents.epoch
        ProgrammeGenerationEvents.post(sourceID: nil)
        ProgrammeGenerationEvents.post(sourceID: UUID())
        #expect(ProgrammeGenerationEvents.epoch >= before + 2)
    }

    /// V-02: Bei geschlossenem Schalter ist die Epoche immer 0 und jeder Token `nil` — ein Vergleich kann nie abweichen.
    @Test func closedGateConsumersIgnoreEpochAndVersion() {
        let closed = EPGConsumerGuard(isEnforced: false)
        ProgrammeGenerationEvents.post(sourceID: nil)
        #expect(closed.epoch == 0)
        #expect(closed.token(EPGReadVersion(stores: [])) == nil)
        #expect(!closed.isEnforced)
        // Die App selbst: folgt dem Freigabeschalter (in 2.0 geöffnet).
        #expect(EPGConsumerGuard.current.isEnforced == EPGSourcesReleaseGate.isOfferedInThisBuild)
        #expect(EPGConsumerGuard.current.epoch > 0)
    }

    @Test func anEnforcedGuardReadsTheCounterAndKeepsTheToken() {
        let enforced = EPGConsumerGuard(isEnforced: true)
        let before = enforced.epoch
        ProgrammeGenerationEvents.post(sourceID: nil)
        #expect(enforced.epoch > before)
        let version = EPGReadVersion(stores: [])
        #expect(enforced.token(version) == version)
        #expect(enforced.token(nil) == nil)
    }

    /// V-19: Reset und Containerwechsel laufen über `postAfterSuccessfulErase` — dieselbe Epoche; ein Fehler sendet nichts.
    @Test func aSuccessfulEraseRaisesTheEpochAndAFailedOneDoesNot() async {
        struct EraseFailure: Error {}
        let before = ProgrammeGenerationEvents.epoch
        ProgrammeGenerationEvents.postAfterSuccessfulErase {}
        let afterSuccess = ProgrammeGenerationEvents.epoch
        #expect(afterSuccess > before)
        // Parallel laufende Tests können die Epoche ebenfalls heben; ein Fehler hebt sie selbst nicht — belegt über
        // den Strom mit eigener Kennung (kein Ereignis dieses Tests).
        let scope = UUID()
        let end = UUID()
        let stream = ProgrammeGenerationEvents.events()
        ProgrammeGenerationEvents.$currentScope.withValue(scope) {
            _ = try? ProgrammeGenerationEvents.postAfterSuccessfulErase { throw EraseFailure() }
            ProgrammeGenerationEvents.post(sourceID: end) // Ende-Zeichen
        }
        var seenInScope = 0
        for await event in stream where event.scope == scope {
            if event.sourceID == end { break }
            seenInScope += 1
        }
        #expect(seenInScope == 0, "kein Ereignis des fehlgeschlagenen Löschens")
    }
}
