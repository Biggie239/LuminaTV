import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (Klasse „Ein Urteil gilt nur für seine Probe, und ein Rückfall muss tatsächlich wirken“):
/// der Bildbeweis im unbestätigten Lauf und ein Urteil, das mit der Bestätigung derselben Probe zusammenfällt.
@Suite("Lauf-Gate: Urteil des Bildbeweises – unbestätigter Lauf und gleiche Probe")
struct PlaybackRunGateHeldStartVerdictTests {
    typealias Gate = PlaybackRunGate

    /// Wie die Engine: Der Rücksprung-Sprung des Gates ist sofort gelandet.
    private func landRewind(_ rig: inout TakeoverRig) {
        let answer = rig.gate.requestSeek(rewindingToStart: true)
        _ = rig.gate.settleSeek(.init(rule: .landed), seekID: answer.seekID ?? -1, for: rig.run)
    }

    private func isUnlocking(_ orders: [Gate.Order]) -> Bool {
        orders.contains(.releasePicture) || orders.contains(.publish(.playing)) || orders.contains(.startWallClock)
            || orders.contains { if case .requestAudioConsent = $0 { true } else { false } }
    }

    /// Ein unbestätigter Lauf: Bilder werden dekodiert und verloren, gezeigt wird keines, Ton und Uhr fehlen.
    private func unconfirmedRig() -> TakeoverRig {
        var rig = TakeoverRig()
        _ = rig.gate.requestSeek(rewindingToStart: true) // Start-Rücksprung der Engine
        _ = rig.gate.settleSeek(.init(rule: .landed), seekID: rig.gate.seek.id, for: rig.run)
        rig.raw(.opening)
        rig.raw(.playing)
        return rig
    }

    @Test("Im unbestätigten Lauf (nur dekodiert und verloren) folgt dem Rücksprung der Neuansatz — er wird nicht abgelehnt")
    func unconfirmedStuckPictureEscalatesToARetry() {
        var rig = unconfirmedRig()
        let first = (0..<5).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        #expect(first.contains(.rewindToStart))
        #expect(rig.gate.phase == .startedRaw, "Ausgangslage: der Lauf ist unbestätigt")
        landRewind(&rig)
        let second = (0..<5).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        #expect(second.filter { $0 == .restartStuckPicture }.count == 1)
        guard case .go = rig.gate.requestRetry(cause: .stuckPicture, snapshot: .init(), for: rig.run) else {
            Issue.record("Der Neuansatz wurde abgelehnt: Das Sicherheitsnetz verpufft im unbestätigten Lauf")
            return
        }
    }

    @Test("Der Neuansatz wegen stehenden Bildes wird in Haltezuständen abgelehnt (Pausenwunsch, Anhalten, offener Sprung)")
    func stuckPictureRetryRespectsHoldStates() {
        var wished = unconfirmedRig()
        _ = wished.gate.requestPause()
        #expect(wished.gate.requestRetry(cause: .stuckPicture, snapshot: .init(), for: wished.run) == .refused)
        var halted = unconfirmedRig()
        halted.raw(.paused)
        #expect(halted.gate.requestRetry(cause: .stuckPicture, snapshot: .init(), for: halted.run) == .refused)
        var seeking = unconfirmedRig()
        _ = seeking.gate.requestSeek()
        #expect(seeking.gate.requestRetry(cause: .stuckPicture, snapshot: .init(), for: seeking.run) == .refused)
        var foreign = unconfirmedRig()
        let other = Gate.RunID(epoch: foreign.run.epoch + 5, generation: 1)
        #expect(foreign.gate.requestRetry(cause: .stuckPicture, snapshot: .init(), for: other) == .refused)
    }

    @Test("Fällt das Urteil „läuft nicht“ mit der ersten Bildmeldung zusammen, kommt nur der Rücksprung heraus")
    func verdictCoincidingWithTheFirstPictureStandsAlone() {
        var rig = unconfirmedRig()
        _ = (0..<4).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        let orders = rig.sample(stuck: true, shownStep: 1) // erstes gezeigtes Bild: bestätigte den Lauf, gegen 26 verlorene
        #expect(orders == [.rewindToStart], "weder Freigabe noch Anfrage noch „spielt“: \(orders)")
        #expect(!isUnlocking(orders))
        #expect(rig.gate.phase == .startedRaw, "die Bestätigung gehört der nächsten Probe")
    }

    @Test("Die nächste Probe holt die Bestätigung nach — der Lauf bleibt nicht unbestätigt")
    func nextSampleCatchesUpTheConfirmation() {
        var rig = unconfirmedRig()
        _ = (0..<4).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        _ = rig.sample(stuck: true, shownStep: 1)
        landRewind(&rig)
        let next = rig.sample(shownStep: 6)
        #expect(rig.gate.phase == .confirmed)
        #expect(next.contains(.releasePicture), "die Bildfreigabe wird nachgeholt")
        #expect(rig.gate.ownPictureShown)
    }

    @Test("Fällt der Neuansatz-Befund mit der Bildmeldung zusammen, kommt nur .restartStuckPicture heraus")
    func restartVerdictCoincidingWithThePictureStandsAlone() {
        var rig = unconfirmedRig()
        _ = (0..<5).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        landRewind(&rig)
        _ = (0..<4).flatMap { _ in rig.sample(stuck: true, shownStep: 0) }
        let orders = rig.sample(stuck: true, shownStep: 1)
        #expect(orders == [.restartStuckPicture], "\(orders)")
    }
}
