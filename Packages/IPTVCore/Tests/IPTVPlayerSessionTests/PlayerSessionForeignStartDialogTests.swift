import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

// B-860 PR 3a: Der Hinweis vor dem Start, wenn ein anderes eigenes Gerät das Konto belegt.
//
// Namensliste (jede Zeile ein Test dieser Suite):
//   aForeignHintBlocksLoadingUntilAnswered
//   aForeignDownloadHintCarriesItsKindAndDeviceName
//   cancellingTheForeignHintDismissesWithoutAHold
//   confirmingTheForeignHintBeginsTheHold
//   resumeHereAfterDisplacementSkipsTheForeignHintExactlyOnce
//   aLateAnswerToAnOldForeignRequestIsIgnored
//   anAdoptedHoldNeverReachesTheForeignGate
//   aLateAssessmentOfASupersededAttemptNeverTouchesTheNewerForeignDialog
//   aLateAssessmentOfASupersededAttemptNeverTouchesTheNewerPauseDialog
//   cancellingDuringTheAssessmentCreatesNeitherDialogNorHold
//
// Harness und Muster stammen aus `PlayerSessionPauseDialogTests` (B-859).
@MainActor
@Suite("PlayerSessionModel – Hinweis „Läuft gerade auf einem anderen Gerät“")
struct PlayerSessionForeignStartDialogTests {
    private static let displacement = PlaybackDisplacement(
        deviceName: "iPad", foreignStartedAt: Date(timeIntervalSince1970: 2_000_000)
    )

    private func harness(
        kind: ChannelKind = .vod
    ) throws -> (harness: SessionHarness, source: SourceSnapshot) {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: kind, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        return (harness, source)
    }

    private func foreign(
        _ kind: ForeignOccupantKind = .playback,
        name: String = "iPad",
        limit: ConnectionLimit = .single(account: "konto")
    ) -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: limit, ownHoldCount: 0, transfer: nil,
            foreign: .init(kind: kind, deviceName: name)
        )
    }

    @Test func aForeignHintBlocksLoadingUntilAnswered() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(foreign())

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }

        // Solange gefragt wird, ist nichts gesperrt, nichts geladen und keine Engine gebaut.
        #expect(harness.factory.makeCalls.count == 0)
        #expect(await harness.sourceHolder.beginCalls.isEmpty)
        #expect(harness.model.pauseDownloadRequest == nil, "Höchstens ein Dialog je Start.")
        #expect(harness.callbacks.count == 0)

        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: true)
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test func aForeignDownloadHintCarriesItsKindAndDeviceName() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(foreign(.download, name: "iPhone"))

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }

        #expect(harness.model.foreignStartRequest?.kind == .download)
        #expect(harness.model.foreignStartRequest?.deviceName == "iPhone")
        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: false)
        await run.value
    }

    @Test func cancellingTheForeignHintDismissesWithoutAHold() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(foreign())
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }

        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: false)
        await run.value

        #expect(harness.model.foreignStartRequest == nil)
        #expect(await harness.sourceHolder.beginCalls.isEmpty, "Abbrechen heißt: keine Sperre.")
        #expect(harness.factory.engines.isEmpty, "Und es wird nichts geladen.")
        #expect(harness.callbacks.count == 1, "Der Player schließt sich genau einmal.")
    }

    @Test func confirmingTheForeignHintBeginsTheHold() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(foreign())
        let factory = harness.factory
        await harness.sourceHolder.setLoadCounter { await MainActor.run { factory.makeCalls.count } }
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }

        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: true)
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }

        #expect(harness.model.foreignStartRequest == nil)
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.engineLoadsAtBegin == [0], "Erst sperren, dann laden.")
        #expect(harness.callbacks.count == 0, "„Abspielen“ schließt den Player nicht.")
        harness.factory.engines[0].finishStateStream()
        await run.value
        #expect(await harness.sourceHolder.endCalls == [source.id])
    }

    @Test func resumeHereAfterDisplacementSkipsTheForeignHintExactlyOnce() async throws {
        let (harness, source) = try harness()
        let first = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine läuft und die Verdrängung ist abonniert") {
            guard harness.model.engine != nil else { return false }
            return await harness.sourceHolder.displacementSubscriptions.count == 1
        }
        await harness.sourceHolder.sendDisplacement(Self.displacement)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { harness.model.isDisplaced }
        await first.value

        // Das andere Gerät belegt das Konto weiter; „Hier weiterschauen“ hat das schon beantwortet.
        await harness.sourceHolder.setAssessment(foreign())
        harness.model.resumeHereAfterDisplacement()
        let second = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Zweite Engine spielt") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        #expect(harness.model.foreignStartRequest == nil, "Nach „Hier weiterschauen“ kein zweiter Hinweis.")
        #expect(await harness.sourceHolder.beginCalls == [source.id, source.id])
        harness.factory.engines[1].finishStateStream()
        await second.value

        // Genau einmal: Der nächste, frische Start fragt wieder.
        harness.model.retryPlayback()
        await sessionWaitUntil("Neuer Versuch ist angefordert") { harness.model.resolveAttempt >= 2 }
        let third = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht wieder") { harness.model.foreignStartRequest != nil }
        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: false)
        await third.value
        #expect(harness.factory.engines.count == 2, "Der dritte Start lädt nach „Abbrechen“ nichts.")
    }

    @Test func aLateAnswerToAnOldForeignRequestIsIgnored() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(foreign())
        let firstRun = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der erste Hinweis steht") { harness.model.foreignStartRequest != nil }
        let oldID = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: oldID, confirmed: false)
        await firstRun.value
        #expect(harness.callbacks.count == 1)

        let secondRun = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der zweite Hinweis steht") { harness.model.foreignStartRequest != nil }
        let newID = try #require(harness.model.foreignStartRequest?.id)
        #expect(newID != oldID)

        // Die späte Antwort auf die alte Frage trifft die neue nicht — weder Bestätigung noch Schließen.
        harness.model.answerForeignStartRequest(id: oldID, confirmed: true)
        harness.model.answerForeignStartRequest(id: oldID, confirmed: false)
        await sessionDrain()
        #expect(harness.model.foreignStartRequest?.id == newID)
        #expect(harness.factory.makeCalls.count == 0)
        #expect(harness.callbacks.count == 1, "Die späte Antwort schließt den Player nicht ein zweites Mal.")

        harness.model.answerForeignStartRequest(id: newID, confirmed: true)
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        harness.factory.engines[0].finishStateStream()
        await secondRun.value
    }

    @Test func anAdoptedHoldNeverReachesTheForeignGate() async throws {
        let (harness, source) = try harness(kind: .live)
        let first = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Erste Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let askedBefore = await harness.sourceHolder.assessCalls

        // Zappen mit Neuaufbau: Jetzt belegt (scheinbar) ein anderes Gerät das Konto, aber die Sperre gehört schon uns.
        await harness.sourceHolder.setAssessment(foreign())
        let second = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Zweite Engine wird gebaut") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }

        #expect(harness.model.foreignStartRequest == nil)
        #expect(await harness.sourceHolder.assessCalls == askedBefore, "Es wird gar nicht erst gefragt.")
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        harness.factory.engines[1].finishStateStream()
        await first.value
        await second.value
    }

    // MARK: Verspätete Auskunft eines ersetzten Versuchs

    @Test func aLateAssessmentOfASupersededAttemptNeverTouchesTheNewerForeignDialog() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(foreign())
        let gate = SessionTestSignal()
        await harness.sourceHolder.holdNextAssessment(at: gate)

        // A hängt an der Auskunft; B ersetzt ihn und erreicht den Dialog.
        let runA = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("A wartet auf die Auskunft") { await harness.sourceHolder.assessCalls == 1 }
        runA.cancel()
        let runB = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis von B steht") { harness.model.foreignStartRequest != nil }
        let idOfB = try #require(harness.model.foreignStartRequest?.id)

        // A kehrt verspätet zurück: Er endet, ohne B anzufassen.
        await gate.open()
        await runA.value
        #expect(harness.model.foreignStartRequest?.id == idOfB, "Bs Frage bleibt bestehen.")
        #expect(harness.factory.makeCalls.count == 0)
        #expect(await harness.sourceHolder.beginCalls.isEmpty, "A sperrt nie.")

        // Bs Continuation ist unversehrt: Die Bestätigung lädt genau einmal.
        harness.model.answerForeignStartRequest(id: idOfB, confirmed: true)
        await sessionWaitUntil("B baut seine Engine") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(harness.factory.makeCalls.count == 1)
        #expect(harness.callbacks.count == 0)
        harness.factory.engines[0].finishStateStream()
        await runB.value
    }

    @Test func aLateAssessmentOfASupersededAttemptNeverTouchesTheNewerPauseDialog() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(PlaybackStartAssessment(
            limit: .single(account: "konto"), ownHoldCount: 0,
            transfer: .init(percent: 40, resumable: true)
        ))
        let gate = SessionTestSignal()
        await harness.sourceHolder.holdNextAssessment(at: gate)

        let runA = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("A wartet auf die Auskunft") { await harness.sourceHolder.assessCalls == 1 }
        runA.cancel()
        let runB = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Die Rückfrage von B steht") { harness.model.pauseDownloadRequest != nil }
        let idOfB = try #require(harness.model.pauseDownloadRequest?.id)

        await gate.open()
        await runA.value
        #expect(harness.model.pauseDownloadRequest?.id == idOfB)
        #expect(harness.factory.makeCalls.count == 0)
        #expect(await harness.sourceHolder.beginCalls.isEmpty)

        harness.model.answerPauseDownloadRequest(confirmed: true)
        await sessionWaitUntil("B baut seine Engine") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(harness.factory.makeCalls.count == 1)
        harness.factory.engines[0].finishStateStream()
        await runB.value
    }

    @Test func cancellingDuringTheAssessmentCreatesNeitherDialogNorHold() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(foreign())
        let gate = SessionTestSignal()
        await harness.sourceHolder.holdNextAssessment(at: gate)

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Versuch wartet auf die Auskunft") { await harness.sourceHolder.assessCalls == 1 }
        // Ein Merker eines anderen Versuchs bleibt unberührt, wenn dieser Versuch abbricht.
        harness.model.suppressForeignHintForAttempt = harness.model.resolveAttempt
        run.cancel()
        await gate.open()
        await run.value

        #expect(harness.model.foreignStartRequest == nil)
        #expect(await harness.sourceHolder.beginCalls.isEmpty)
        #expect(harness.factory.makeCalls.count == 0)
        #expect(harness.model.suppressForeignHintForAttempt == harness.model.resolveAttempt,
                "Der abgebrochene Versuch verbraucht keinen Merker.")
    }
}
