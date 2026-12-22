import Foundation
import Testing
import IPTVMetadata
import IPTVPairing
import IPTVSync
import SwiftData
@testable import IPTVPlayer_iOS

/// B-909 PR 4 (Plan 8.2): Der Empfang des MDBList-Schlüssels an der Vertrauensgrenze — Art und Schlüssel werden
/// geprüft, **bevor** der Kontoabruf läuft, und ein Misserfolg erreicht nie den Speicher. Der Kontoabruf kommt
/// als Closure; es gibt keinen Netzkontakt. Testschlüssel sind erfundene Zeichenketten.
@Suite struct MDBListKeyTransferHostedTests {
    private let fakeKey = "zzkey0testkey1only2fake3"

    private func payload(_ text: String, kind: PairingDraftKind = .mdblistKey) -> PairingDraftPayload {
        PairingDraftPayload(kind: kind, displayName: "", secret: Data(text.utf8))
    }

    /// Zählt Kontoabrufe und merkt sich den geprüften Schlüssel.
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [String] = []
        var calls: [String] { lock.withLock { keys } }
        func record(_ key: String) { lock.withLock { keys.append(key) } }
    }

    @Test func aCleanKeyIsCheckedAndConnects() async {
        let probe = Probe()
        let result = await MDBListKeyTransfer.receive(payload(fakeKey)) { key in
            probe.record(key)
            return .connected(username: "anna")
        }
        #expect(result == .connected)
        #expect(probe.calls == [fakeKey])
    }

    /// Jede unzulässige Nutzlast endet **vor** dem Kontoabruf.
    @Test(arguments: ["", " ", "mit leerzeichen", " zzkey0testkey1only2fake3", "umläut", "key\nzwei"])
    func aBadKeyNeverReachesTheAccountCall(text: String) async {
        let probe = Probe()
        let result = await MDBListKeyTransfer.receive(payload(text)) { key in
            probe.record(key)
            return .connected(username: nil)
        }
        #expect(result == .refused(.invalidKey))
        #expect(probe.calls.isEmpty)
    }

    @Test func anOversizedKeyNeverReachesTheAccountCall() async {
        let probe = Probe()
        let big = PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: Data(repeating: 0x61, count: 5_000))
        let result = await MDBListKeyTransfer.receive(big) { key in
            probe.record(key)
            return .connected(username: nil)
        }
        #expect(result == .refused(.invalidKey))
        #expect(probe.calls.isEmpty)
    }

    /// Eine Quelle (oder jede andere Art) wird nie als Schlüssel behandelt, auch wenn die Bytes wie einer aussehen.
    @Test(arguments: [PairingDraftKind.m3u, .xtream, .tmdbKey])
    func aNonKeyKindIsRefusedWithoutAnAccountCall(kind: PairingDraftKind) async {
        let probe = Probe()
        let result = await MDBListKeyTransfer.receive(payload(fakeKey, kind: kind)) { key in
            probe.record(key)
            return .connected(username: nil)
        }
        #expect(result == .refused(.invalidKey))
        #expect(probe.calls.isEmpty)
    }

    /// Jede Zeile der Meldungstabelle erreicht den Nutzer als dieselbe Meldung wie in den Einstellungen.
    @Test func everyConnectFailureMapsToTheSettingsMessage() async {
        let later = Date(timeIntervalSince1970: 2_000_000_000)
        let cases: [(MDBListConnectOutcome, MDBListSettingsMessage)] = [
            (.invalidInput, .invalidInput),
            (.invalidKey, .invalidKey),
            (.accountRejected, .accountRejected),
            (.rateLimited(until: later, isDailyLimit: true), .rateLimited(until: later, isDailyLimit: true)),
            (.unreachable, .unreachable),
            (.storageFailed, .storageFailed),
            (.resetInProgress, .resetInProgress)
        ]
        for (outcome, message) in cases {
            let result = await MDBListKeyTransfer.receive(payload(fakeKey)) { _ in outcome }
            #expect(result == .refused(message))
        }
    }

    /// Ein überholter Vorgang (Trennen, anderes Verbinden) zeigt nichts und übernimmt nichts.
    @Test func aSupersededConnectIsNotShownAndNotTaken() async {
        let result = await MDBListKeyTransfer.receive(payload(fakeKey)) { _ in .superseded }
        #expect(result == .superseded)
    }

    // MARK: - iPhone-Seite

    @Test func theStoredKeyBecomesAKeyPayloadAndNothingElse() {
        let made = MDBListKeyTransfer.payload(forStoredKey: Data(fakeKey.utf8))
        #expect(made?.kind == .mdblistKey)
        #expect(made?.secret == Data(fakeKey.utf8))
        #expect(made?.displayName == "")
        #expect(MDBListKeyTransfer.payload(forStoredKey: nil) == nil)
        #expect(MDBListKeyTransfer.payload(forStoredKey: Data(" kaputt ".utf8)) == nil)
    }

    @Test func aTypedKeyIsCleanedLikeTheSettingsInputAndRefusedWhenInvalid() {
        #expect(MDBListKeyTransfer.payload(forTypedKey: "  \(fakeKey)\n")?.secret == Data(fakeKey.utf8))
        #expect(MDBListKeyTransfer.payload(forTypedKey: "") == nil)
        #expect(MDBListKeyTransfer.payload(forTypedKey: "mit leerzeichen") == nil)
        #expect(MDBListKeyTransfer.payload(forTypedKey: "umläut") == nil)
    }

    /// Was das iPhone schickt, nimmt der Apple TV an (Hin und zurück).
    @Test func whatThePhoneSendsTheTVAccepts() async throws {
        let sent = MDBListKeyTransfer.payload(forTypedKey: fakeKey)
        let result = await MDBListKeyTransfer.receive(try #require(sent)) { _ in .connected(username: nil) }
        #expect(result == .connected)
    }
}

/// Bestätigung am iPhone und verzögerter Abschluss.
@Suite struct MDBListSendConfirmationHostedTests {
    private let fakeKey = "zzkey0testkey1only2fake3"
    private let offerA = MDBListService.TransferOffer(username: "anna", proof: "nachweis-a")
    private let offerB = MDBListService.TransferOffer(username: "berta", proof: "nachweis-b")

    /// Unveränderter Schlüssel: Der Nachweis passt, die Nutzlast geht hinaus.
    @Test func anUnchangedKeyIsSent() async {
        let key = fakeKey
        let decision = await MDBListKeyTransfer.decide(
            usesStoredKey: true, proof: "nachweis-a", typedKey: "",
            storedKey: { $0 == "nachweis-a" ? Data(key.utf8) : nil }, currentOffer: { nil }
        )
        #expect(decision == .send(PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: Data(fakeKey.utf8))))
    }

    /// A angezeigt, B eingesetzt: Der Dienst gibt für A nichts heraus — keine Nutzlast, neue Bestätigung für B.
    @Test func aSwappedKeyNeedsANewConfirmation() async {
        let offer = offerB
        let decision = await MDBListKeyTransfer.decide(
            usesStoredKey: true, proof: "nachweis-a", typedKey: "", storedKey: { _ in nil }, currentOffer: { offer }
        )
        #expect(decision == .reconfirm(offerB))
    }

    /// A angezeigt, A entfernt: keine Nutzlast, die Bestätigung wird zur Eingabe.
    @Test func aRemovedKeyNeedsANewConfirmationWithoutAnOffer() async {
        let decision = await MDBListKeyTransfer.decide(
            usesStoredKey: true, proof: "nachweis-a", typedKey: "", storedKey: { _ in nil }, currentOffer: { nil }
        )
        #expect(decision == .reconfirm(nil))
        let noProof = await MDBListKeyTransfer.decide(
            usesStoredKey: true, proof: nil, typedKey: "", storedKey: { _ in Data("x".utf8) }, currentOffer: { nil }
        )
        #expect(noProof == .reconfirm(nil))
    }

    @Test func aTypedKeyIsCleanedAndABadOneFails() async {
        let typed = await MDBListKeyTransfer.decide(
            usesStoredKey: false, proof: nil, typedKey: " \(fakeKey)\n", storedKey: { _ in nil }, currentOffer: { nil }
        )
        #expect(typed == .send(PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: Data(fakeKey.utf8))))
        let bad = await MDBListKeyTransfer.decide(
            usesStoredKey: false, proof: nil, typedKey: "mit leerzeichen", storedKey: { _ in nil }, currentOffer: { nil }
        )
        #expect(bad == .failed)
    }

    // MARK: - Verzögerter Abschluss

    @MainActor @Test func theFinishRunsWhenTheSessionIsStillCurrent() async {
        var finished = 0
        let ran = await DelayedFinish.run(after: .milliseconds(10), isCurrent: { true }, action: { finished += 1 })
        #expect(ran)
        #expect(finished == 1)
    }

    /// Erfolg A, dann „Code neu anzeigen“ B: Die Kennung hat gewechselt, A schließt nichts.
    @MainActor @Test func aReplacedSessionDoesNotFinish() async {
        var generation = 1
        var finished = 0
        let mine = generation
        let task = Task { @MainActor in
            await DelayedFinish.run(after: .milliseconds(50), isCurrent: { mine == generation }, action: { finished += 1 })
        }
        generation = 2 // „Code neu anzeigen“ vor Ablauf der Wartezeit
        #expect(await task.value == false)
        #expect(finished == 0)
    }

    /// Abbruch (Karte neu eingehängt, Bildschirm verlassen) setzt nichts.
    @MainActor @Test func aCancelledSessionDoesNotFinish() async {
        var finished = 0
        let task = Task { @MainActor in
            await DelayedFinish.run(after: .seconds(5), isCurrent: { true }, action: { finished += 1 })
        }
        task.cancel()
        #expect(await task.value == false)
        #expect(finished == 0)
    }
}

/// Aktionskennung, Sitzungskennung und Dienst-Herkunft.
@Suite struct MDBListActionGateHostedTests {
    /// Jede neue Aktion entwertet alle älteren — Verbinden, Trennen und Statuslesung teilen sich die eine Kennung.
    @Test func aNewActionInvalidatesEveryOlderOne() {
        var gate = MDBListActionGate()
        let connect = gate.begin()
        #expect(gate.accepts(connect))
        let disconnect = gate.begin()
        #expect(!gate.accepts(connect), "Der alte Rücklauf darf die neuere Aktion nicht überschreiben.")
        #expect(gate.accepts(disconnect))
        let status = gate.begin()
        #expect(!gate.accepts(disconnect))
        #expect(gate.accepts(status))
    }

    /// Verlassen entwertet alles Laufende.
    @Test func invalidatingDropsEverythingRunning() {
        var gate = MDBListActionGate()
        let running = gate.begin()
        gate.invalidate()
        #expect(!gate.accepts(running))
    }

    /// „Code neu anzeigen“ entwertet die laufende Sitzung sofort — auch wenn ihre Aufgabe noch nicht abgebrochen ist.
    @MainActor @Test func theReloadInvalidatesTheOldSessionImmediately() async {
        var gate = MDBListActionGate()
        let sessionA = gate.current
        var finishedA = 0
        // Die Aufgabe von A wird bewusst NICHT abgebrochen.
        let taskA = Task { @MainActor in
            await DelayedFinish.run(after: .milliseconds(80), isCurrent: { gate.accepts(sessionA) }, action: { finishedA += 1 })
        }
        gate.begin() // Reload-Aktion: synchron, vor jeder Abbruchverarbeitung
        let sessionB = gate.current
        #expect(await taskA.value == false)
        #expect(finishedA == 0)
        #expect(gate.accepts(sessionB), "Die neue Sitzung bleibt offen.")
    }

    // MARK: - Dienst-Herkunft

    #if DEBUG
    private func container() throws -> ModelContainer { try ModelContainerFactory.makeInMemoryContainer() }

    @Test func withoutTheArgumentTheRealServiceIsUsed() throws {
        let made = MDBListServiceFactory.make(modelContainer: try container(), arguments: [], preview: { throw MDBListService.PreviewError.suiteUnavailable })
        #expect(made != nil)
    }

    /// Beide Initialisierungsfehler des Testmodus enden ohne Dienst — nie mit dem echten.
    @Test(arguments: [MDBListService.PreviewError.suiteUnavailable, .containerUnavailable])
    func aFailingPreviewNeverFallsBackToTheRealService(error: MDBListService.PreviewError) throws {
        let made = MDBListServiceFactory.make(
            modelContainer: try container(), arguments: [MDBListServiceFactory.previewArgument], preview: { throw error }
        )
        #expect(made == nil)
    }

    @Test func aWorkingPreviewIsUsed() throws {
        let made = MDBListServiceFactory.make(
            modelContainer: try container(), arguments: [MDBListServiceFactory.previewArgument],
            preview: { try MDBListService.preview() }
        )
        #expect(made != nil)
    }
    #endif
}
