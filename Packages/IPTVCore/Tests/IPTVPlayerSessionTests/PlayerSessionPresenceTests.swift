import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Die Buchführung, an der B-777 hängt: Solange ein Player präsent ist, startet keine
/// automatische Aktualisierung. Das Paket meldet das Ende der Präsenz über
/// `PlayerPresencePort`; im Produktionscode meldet sich dort der
/// `PlayerPresenceTracker` ab.
///
/// **Eine Übergabe an Bild-in-Bild ist kein Ende** — dort wandert die Anmeldung mit in den
/// Holder. Genau diese Unterscheidung prüfen die Fälle hier, inklusive der Zweige, die vor PR #469
/// gar nicht liefen: ablehnender Holder, gar keine Engine, und ein Abbau vor
/// dem Anhängen der Abhängigkeiten.
@MainActor
@Suite("PlayerSessionModel – Präsenz-Buchführung")
struct PlayerSessionPresenceTests {
    @Test("B-777: ein Abbau ohne Bild-in-Bild meldet das Ende der Player-Präsenz")
    func disappearWithoutPiPEndsPlayerPresence() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)

        harness.model.handleDisappear(isPiPActive: false)

        #expect(harness.pipHolder.detachCalls == 0)
        #expect(harness.pipHolder.releaseCalls == 1)
        #expect(engine.teardownCount == 1)
        #expect(harness.callbacks.presenceEndedCount == 1)

        await run.value
    }

    @Test("B-777: lehnt der Holder die Übergabe ab, endet die Player-Präsenz trotzdem")
    func disappearEndsPlayerPresenceWhenHolderRefusesDetach() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = true
        // Der Holder sagt nicht immer ja: Genau dieser Zweig steuert seit B-772 PR B die
        // Abmeldung des Präsenz-Zählers.
        harness.pipHolder.shouldDetach = false

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine für PiP wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)

        harness.model.handleDisappear(isPiPActive: true)

        #expect(harness.pipHolder.detachCalls == 1)
        #expect(harness.pipHolder.isHolding(engine) == false)
        #expect(harness.pipHolder.releaseCalls == 1)
        #expect(engine.teardownCount == 1)
        #expect(harness.callbacks.presenceEndedCount == 1)

        await run.value
    }

    @Test("B-777: ein Abbau ohne jede Engine meldet das Ende der Player-Präsenz")
    func disappearWithoutEngineEndsPlayerPresence() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )

        harness.model.handleDisappear(isPiPActive: true)

        #expect(harness.pipHolder.detachCalls == 0)
        #expect(harness.pipHolder.releaseCalls == 0)
        #expect(harness.callbacks.presenceEndedCount == 1)
    }

    @Test("B-777: ein Abbau VOR dem Anhängen der Abhängigkeiten läuft durch, statt abzubrechen")
    func disappearBeforeAttachDoesNotTrap() throws {
        let source = makeSessionSource()
        // Bewusst ohne SessionHarness: Der hängt die Abhängigkeiten schon im Initializer an, und
        // genau deren Fehlen ist hier der Prüfgegenstand.
        let model = PlayerSessionModel(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source,
            resumePolicy: .automatic,
            resumeSession: nil,
            context: nil,
            autoplayQueue: nil,
            presence: PlayerPresencePort(began: {}, ended: {})
        )

        // Vor der Korrektur lief dieser Aufruf über `attachedDependencies` und damit in einen
        // `preconditionFailure` — in Debug wie in Release.
        model.handleDisappear(isPiPActive: false)

        // Der Beweis ist, dass die Zeile darüber zurückkehrt. Eine Zusicherung auf
        // `model.dependencies` wäre nur der Aufbau des Tests, nicht sein Ergebnis.
        #expect(model.engine == nil)
    }
}
