import Foundation
import Testing
@testable import IPTVPlayback

/// Prüfstand für Übernahmeläufe mit Statistikproben (B-930 D2-4): ein Gate, eine Uhr, kumulative Zähler.
struct TakeoverRig {
    typealias Gate = PlaybackRunGate

    var gate = Gate()
    var run: Gate.RunID
    var startOrders: [Gate.Order]
    var clock = 100.0
    private(set) var shown = 0
    private(set) var lost = 0
    private(set) var decoded = 0

    init(reason: Gate.StartReason = .takeover) {
        let started = gate.begin(reason, generation: 1, profile: .init(isLive: true))!
        run = started.runID
        startOrders = started.orders
    }

    var stamp: Gate.Stamp { Gate.Stamp(epoch: gate.current?.epoch ?? 0, role: .active) }

    @discardableResult
    mutating func raw(_ event: VLC4SignalTranslator.Event) -> [Gate.Order] { gate.receive(event, stamp: stamp) }

    /// Eine Statistikprobe im Abstand von 0,5 s. `stuck`: Das Bild steht (13 verlorene je Probe).
    @discardableResult
    mutating func sample(
        stuck: Bool = false, picture: Gate.PictureExpectation = .expected, timed: Bool = true, advance: Double = 0.5,
        shownStep: Int = 6, lostStep: Int? = nil
    ) -> [Gate.Order] {
        clock += advance
        let lostStep = lostStep ?? (stuck ? 13 : 0)
        shown += shownStep
        lost += lostStep
        decoded += shownStep + lostStep
        let reading = Gate.Reading(
            evidence: .init(displayedPicturesGain: shown), outputGrew: true, picture: picture,
            uptime: timed ? clock : nil, lostPicturesGain: lost, decodedVideoGain: decoded
        )
        return gate.noteEvidence(reading, for: run)
    }

    /// Mehrere Proben; liefert alle Aufträge in Reihenfolge.
    @discardableResult
    mutating func samples(_ count: Int, stuck: Bool = false) -> [Gate.Order] {
        (0..<count).flatMap { _ in sample(stuck: stuck) }
    }

    /// Stellt einen bestätigten, spielenden Lauf her: Roh-`Playing`, erstes Bild, Tonzustimmung erteilt.
    mutating func confirmedAndGranted() {
        raw(.opening)
        raw(.playing)
        sample()
        _ = gate.audioConsent(.granted, ticket: gate.ticketOrIssue, for: run)
    }

    mutating func resetCounters() {
        (shown, lost, decoded) = (0, 0, 0)
    }
}

/// B-930 D2-4 (P-Start, P-Proof, R-B1, P-Release): Start-Rücksprung, Bildbeweis, Rücksprung und Bildfreigabe im Gate.
@Suite("Lauf-Gate: Rücksprung, Bildbeweis und Sicherheitsnetz der Übernahme")
struct PlaybackRunGateHeldStartTests {
    typealias Gate = PlaybackRunGate

    private func hasUnlock(_ orders: [Gate.Order]) -> Bool {
        orders.contains(.setAudioMuted(false)) || orders.contains(.publish(.playing)) || orders.contains(.startWallClock)
    }

    // MARK: - U3b: Rücksprung im Start

    @Test("U3b: Der Start einer Übernahme liefert openMedia, rewindToStart, sendPlay — unmittelbar hintereinander")
    func takeoverStartsWithTheRewindRightBeforePlay() throws {
        let rig = TakeoverRig()
        let open = try #require(rig.startOrders.firstIndex(of: .openMedia(muted: true)))
        let rewind = try #require(rig.startOrders.firstIndex(of: .rewindToStart))
        let play = try #require(rig.startOrders.firstIndex(of: .sendPlay))
        #expect(open + 1 == rewind && rewind + 1 == play)
        #expect(rig.startOrders.filter { $0 == .rewindToStart }.count == 1, "genau einmal im Start, nie doppelt")
        #expect(!hasUnlock(rig.startOrders), "A3: Der Rücksprung gibt weder Ton noch „spielt“ noch Uhr frei")
    }

    @Test("U3b: Der Start-Rücksprung lässt den gemeinsamen Verbrauchsmerker von R-B1/R-B2 unberührt und gibt genau eine Erlaubnis")
    func startRewindLeavesTheSharedMarkerUntouched() {
        var rig = TakeoverRig()
        #expect(!rig.gate.rewindConsumed && rig.gate.rewindGrants == 1)
        #expect(rig.gate.requestSeek(rewindingToStart: true).allowed, "die Engine führt den Start-Rücksprung aus")
        #expect(!rig.gate.requestSeek(rewindingToStart: true).allowed, "ein zweiter Rücksprung-Sprung ohne Auftrag wird abgelehnt")
        #expect(!rig.gate.rewindConsumed)
    }

    @Test("K1/B11: beginTakeover ist total — Start und Ticket zusammen, dieselben Aufträge wie begin(.takeover)")
    func beginTakeoverIsTotal() {
        var viaBegin = Gate()
        let begun = viaBegin.begin(.takeover, generation: 3, profile: .init(isLive: true))
        var viaTakeover = Gate()
        let takeover = viaTakeover.beginTakeover(generation: 3, profile: .init(isLive: true))
        #expect(takeover.started.orders == begun?.orders)
        #expect(takeover.started.runID == begun?.runID)
        #expect(takeover.ticket == viaTakeover.handoffTicket, "das Ticket gehört zu diesem Start")
        #expect(viaTakeover == viaBegin, "derselbe Zustand")
        // Auch nach einem Fehler (der automatische Starts verweigert) liefert die Übernahme einen Start.
        var failed = Gate()
        _ = failed.begin(.load, generation: 1)
        _ = failed.fail()
        let again = failed.beginTakeover(generation: 2, profile: .init(isLive: true))
        #expect(again.started.orders.contains(.rewindToStart) && failed.handoffTicket == again.ticket)
    }

    @Test("U3b: Kein anderer Startgrund enthält den Rücksprung")
    func noOtherReasonRewindsAtStart() {
        for reason: Gate.StartReason in [.load, .replay, .mediaChange] {
            #expect(!TakeoverRig(reason: reason).startOrders.contains(.rewindToStart), "\(reason)")
        }
    }

    @Test("U3b: Der Neuansatz einer Übernahme hat weder Rücksprung (er öffnet an der Ansatzstelle) noch Beweis")
    func retryHasNoRewindNoProof() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        rig.sample()
        guard case .go(let started, _) = rig.gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: rig.run) else {
            Issue.record("Neuansatz nicht möglich")
            return
        }
        rig.run = started.runID
        rig.resetCounters()
        #expect(!started.orders.contains(.rewindToStart), "nie beim Neuansatz: Ein Rücksprung höbe die Ansatzstelle auf")
        // D2-4b: Der Beweis läuft in jedem Lauf, löst im Neuansatz aber nie einen Rücksprung aus.
        #expect(!rig.gate.takeoverRun && rig.gate.pictureProof == HeldStartPictureProof())
        rig.raw(.opening)
        rig.raw(.playing)
        rig.sample()
        let all = rig.samples(8, stuck: true)
        #expect(!all.contains(.rewindToStart) && !all.contains(.restartStuckPicture), "ein Neuansatz-Lauf hat keinen Beweis")
    }

    // MARK: - R-B2: Bildbeweis

    @Test("R-B2: Läuft das Bild, gibt es keinen Rücksprung und der Beweis ist erledigt")
    func runningPictureFinishesTheProof() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        let orders = rig.samples(8)
        #expect(!orders.contains(.rewindToStart) && !orders.contains(.restartStuckPicture))
        #expect(rig.gate.pictureProof == nil, "erledigt")
    }

    @Test("R-B2: Steht das Bild, folgt genau einmal der Rücksprung — frühestens 2,0 s nach der ersten zählbaren Probe")
    func stuckPictureRewindsOnceAfterTwoSeconds() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        var rewinds = 0
        var firstAt: Int?
        for index in 1...5 {
            let orders = rig.sample(stuck: true)
            if orders.contains(.rewindToStart) {
                rewinds += 1
                firstAt = firstAt ?? index
            }
        }
        #expect(rewinds == 1)
        // Probe 1 ist die Basis (t = 0), Probe 5 liegt bei t = 2,0 s.
        #expect(firstAt == 5)
    }

    @Test("Der Rücksprung gibt nichts frei: kein Entstummen, kein „spielt“, kein Uhrstart")
    func rewindUnlocksNothing() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        let orders = rig.samples(5, stuck: true)
        #expect(orders.contains(.rewindToStart))
        #expect(!hasUnlock(orders), "A3")
        #expect(rig.gate.audioHeld && rig.gate.handoffTicket != nil, "die Übernahmephase bleibt offen")
    }

    @Test("K4: Steht das Bild auch nach dem Rücksprung, gilt der vorhandene Fehlerweg — kein zweiter Rücksprung")
    func secondFailureUsesTheExistingPath() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(5, stuck: true)
        let after = rig.samples(8, stuck: true)
        #expect(!after.contains(.rewindToStart), "höchstens einmal je Lauf")
        #expect(after.filter { $0 == .restartStuckPicture }.count == 1)
        #expect(rig.gate.pictureProof == nil)
    }

    @Test("K4: Läuft das Bild nach dem Rücksprung, ist der Beweis erledigt und es bleibt bei einem Rücksprung")
    func recoveryAfterRewindFinishesTheProof() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(5, stuck: true)
        let after = rig.samples(8)
        #expect(!after.contains(.rewindToStart) && !after.contains(.restartStuckPicture))
        #expect(rig.gate.pictureProof == nil)
    }

    @Test("K3: Proben ohne Zeitstempel (Synthese, fehlende Statistik) sind kein Urteil und rücken den Beweis nicht vor")
    func samplesWithoutTimestampDoNotCount() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.sample(stuck: true)
        let untimed = (0..<12).flatMap { _ in rig.sample(stuck: true, timed: false) }
        #expect(!untimed.contains(.rewindToStart))
        // Die zeitgestempelte Folge beginnt danach frisch (die Lücke bricht die frühere ab): Basis, dann 2,0 s bis zum Urteil.
        #expect(rig.samples(4, stuck: true).contains(.rewindToStart) == false)
        #expect(rig.sample(stuck: true).contains(.rewindToStart))
    }

    @Test("K3: Eine noch unbekannte Videospur ist kein negatives Urteil; eine spät erkannte beginnt den Beweis")
    func lateVideoTrackStartsTheProof() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        let unknown = (0..<10).flatMap { _ in rig.sample(stuck: true, picture: .unknown) }
        #expect(!unknown.contains(.rewindToStart))
        #expect(rig.gate.pictureProof == HeldStartPictureProof(), "unbekannte Spur: keine Basis")
        let known = rig.samples(4, stuck: true)
        #expect(!known.contains(.rewindToStart), "frühestens 2,0 s nach der ersten bekannten Probe")
        #expect(rig.sample(stuck: true).contains(.rewindToStart))
    }

    @Test("K3: Pause, unaufgefordertes Anhalten und Ablehnung unterbrechen den Beweis beim Übergang, nicht erst bei der Probe")
    func transitionsInterruptTheProof() {
        let fresh = HeldStartPictureProof()
        // Pausenwunsch ohne Zwischenprobe
        var paused = TakeoverRig()
        paused.confirmedAndGranted()
        _ = paused.samples(2, stuck: true)
        #expect(paused.gate.pictureProof != fresh, "vorher läuft eine Folge")
        _ = paused.gate.requestPause()
        #expect(paused.gate.pictureProof == fresh, "Pausenwunsch")
        // Selbstanhalten
        var halted = TakeoverRig()
        halted.confirmedAndGranted()
        _ = halted.samples(2, stuck: true)
        halted.raw(.paused)
        #expect(halted.gate.pictureProof == fresh, "Roh-Paused ohne Wunsch")
        // Ablehnung der Zustimmung
        var denied = TakeoverRig()
        denied.raw(.opening)
        denied.raw(.playing)
        _ = denied.sample(stuck: true)
        _ = denied.sample(stuck: true)
        #expect(denied.gate.pictureProof != fresh)
        _ = denied.gate.audioConsent(.denied, ticket: denied.gate.ticketOrIssue, for: denied.run)
        #expect(denied.gate.pictureProof == fresh, "Ablehnung")
    }

    @Test("K3: Pause → Play ohne Zwischenprobe: Die Folge vor der Pause zählt nicht als Fortsetzung der Folge danach")
    func pauseThenPlayStartsAFreshBasis() {
        var rig = TakeoverRig()
        rig.confirmedAndGranted()
        _ = rig.samples(2, stuck: true)            // 3 Proben der alten Folge
        _ = rig.gate.requestPause()
        rig.raw(.paused)
        _ = rig.gate.requestPlay()                  // R-B1 verbraucht den Rücksprung (VLC war angehalten)
        rig.raw(.playing)
        // Ohne die Unterbrechung wäre die 5. Probe insgesamt schon das Urteil „zweiter Fehlschlag“.
        let next = rig.samples(2, stuck: true)
        #expect(!next.contains(.restartStuckPicture) && !next.contains(.rewindToStart))
    }

    @Test("K3: Pausenwunsch, Selbstanhalten und offener Sprung machen eine Probe unzählbar")
    func uncountableStates() {
        // Pausenwunsch
        var wished = TakeoverRig()
        wished.raw(.opening)
        wished.raw(.playing)
        _ = wished.gate.requestPause()
        #expect(!wished.samples(10, stuck: true).contains(.rewindToStart), "Pausenwunsch")
        // Selbstanhalten
        var halted = TakeoverRig()
        halted.raw(.opening)
        halted.raw(.playing)
        halted.sample()
        halted.raw(.paused)
        #expect(halted.gate.selfHalted)
        #expect(!halted.samples(10, stuck: true).contains(.rewindToStart), "Selbstanhalten")
    }

    @Test("Ein Nutzersprung beendet den Beweis; danach gibt es keinen Rücksprung mehr")
    func userSeekEndsTheProof() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(2, stuck: true)
        _ = rig.gate.requestSeek()
        #expect(rig.gate.pictureProof == nil)
        _ = rig.gate.settleSeek(.init(rule: .landed), seekID: rig.gate.seek.id, for: rig.run)
        #expect(!rig.samples(10, stuck: true).contains(.rewindToStart))
    }

    @Test("Ein offenes Ende-Urteil lässt den Beweis ruhen; ein fremder Lauf ändert nichts")
    func pendingVerdictAndForeignRun() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(2, stuck: true)
        // fremder Lauf
        let foreign = Gate.RunID(epoch: rig.run.epoch + 7, generation: rig.run.generation)
        let before = rig.gate
        let reading = Gate.Reading(
            evidence: .init(displayedPicturesGain: 99), outputGrew: true, picture: .expected, uptime: 999,
            lostPicturesGain: 999, decodedVideoGain: 999
        )
        #expect(rig.gate.noteEvidence(reading, for: foreign).isEmpty)
        #expect(rig.gate == before, "A2: fremder Lauf")
        // offenes Urteil (Roh-`Stopping` im bestätigten Lauf)
        #expect(rig.raw(.stopping) == [.evaluateRunEnd])
        #expect(!rig.samples(10, stuck: true).contains(.rewindToStart), "ruht beim offenen Urteil")
    }

    // MARK: - K5: Der Rücksprung über den Sprungweg

    @Test("K5: Der Rücksprung ist ein Sprung des Gates — nur mit einem ausgegebenen Auftrag, ohne den Beweis zu beenden")
    func rewindSeekIsBoundToAnIssuedOrder() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        let first = rig.gate.requestSeek(rewindingToStart: true)
        #expect(first.allowed, "Erlaubnis aus dem Start-Auftrag")
        #expect(!rig.gate.requestSeek(rewindingToStart: true).allowed, "ohne Auftrag abgelehnt")
        _ = rig.gate.settleSeek(.init(rule: .landed), seekID: first.seekID ?? -1, for: rig.run) // wie die Engine: sofort gelandet
        _ = rig.samples(5, stuck: true) // R-B2 gibt einen weiteren Auftrag aus
        let proofBefore = rig.gate.pictureProof
        let answer = rig.gate.requestSeek(rewindingToStart: true)
        #expect(answer.allowed && answer.seekID != nil)
        #expect(rig.gate.pictureProof == proofBefore, "der Rücksprung beendet den Beweis nicht")
        // Ein Nutzersprung dagegen beendet ihn.
        _ = rig.gate.requestSeek()
        #expect(rig.gate.pictureProof == nil)
    }

    @Test("K5: Der Rücksprung für einen Lauf ohne Übernahme oder nach dem Ende wird abgelehnt")
    func rewindSeekRefusedOutsideTheTakeoverRun() {
        var load = TakeoverRig(reason: .load)
        #expect(!load.gate.requestSeek(rewindingToStart: true).allowed)
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(5, stuck: true)
        _ = rig.gate.fail()
        #expect(!rig.gate.requestSeek(rewindingToStart: true).allowed)
    }
}

/// B-986: Das Fenster des Urteils, das den Rücksprung auslöste, steht für das Protokoll bereit.
@Suite("Lauf-Gate: Fenster des Bildbeweises")
struct PlaybackRunGateProofWindowTests {
    @Test("Das Gate merkt sich das Fenster des Urteils, das den Rücksprung auslöste; ein neuer Lauf beginnt ohne (B-986)")
    func theRewindKeepsTheWindowOfItsVerdict() {
        var rig = TakeoverRig()
        #expect(rig.gate.lastPictureProofWindow == nil, "der Start-Rücksprung hat kein Fenster")
        rig.raw(.opening)
        rig.raw(.playing)
        let orders = rig.samples(5, stuck: true)
        #expect(orders.contains(.rewindToStart))
        #expect(rig.gate.lastPictureProofWindow == HeldStartPictureProof.Window(
            seconds: 1.0, displayedPictures: 12, lostPictures: 26, decodedVideo: 38
        ))
        _ = rig.gate.begin(.takeover, generation: 2, profile: .init(isLive: true))
        #expect(rig.gate.lastPictureProofWindow == nil)
    }
}
