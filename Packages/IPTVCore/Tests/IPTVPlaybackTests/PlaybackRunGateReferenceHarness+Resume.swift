import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b: Das Gegenmittel im Prüfstand — Ausführung der Aufträge wie die Engine und die am Gate gemessenen Invarianten B1–B8.
extension RefHarness {
    /// Die Engine führt das ausgegebene `.reopenHeld` aus (am Ende der äußersten Folge, K4): `requestRetry(.heldResume)`, bei
    /// Ablehnung der Ausweg des Gates. Ohne ausgegebenen Auftrag ist es ein fremder Aufruf, der nichts ändern darf.
    mutating func reopenAnswer() -> [PlaybackRunGate.Order] {
        guard let current = gate.current else { return [] }
        guard let target = pendingReopen else {
            let before = gate
            let answer = gate.requestRetry(cause: .heldResume, snapshot: .init(), for: current)
            check(answer == .refused && gate == before, "D9: Neuöffnen ohne Erlaubnis angenommen")
            return []
        }
        pendingReopen = nil
        switch gate.requestRetry(cause: .heldResume, snapshot: .init(), for: target) {
        case .go(let started, _):
            run = started.runID
            (shown, lost, decoded) = (0, 0, 0)
            releaseCount = 0
            return started.orders
        case .giveUp(let orders): return orders
        case .refused: return gate.heldReopenFallback(for: target)
        }
    }

    /// Die Engine führt `.resyncHeldPosition` über den Sprungweg des Gates aus (K5): erlaubt, unterbricht den Bildbeweis (beendet ihn
    /// nicht) und lässt den Sprung offen, bis `seekLanded` oder `seekTimedOut` ihn einordnet.
    mutating func performResyncIfOrdered(_ orders: [PlaybackRunGate.Order]) {
        if orders.contains(.reopenHeld) { pendingReopen = gate.current }
        guard orders.contains(.resyncHeldPosition) else { return }
        let proofBefore = gate.pictureProof
        let answer = gate.requestSeek(resyncingHeld: true)
        check(answer.allowed && answer.seekID != nil, "K5: Gegenmittel-Sprung abgelehnt")
        check(gate.heldResyncGrants == 0, "K5: Erlaubnis nicht verbraucht")
        check(gate.pictureProof == proofBefore.map { _ in HeldStartPictureProof() }, "K5: Gegenmittel-Sprung hat den Beweis beendet statt unterbrochen")
    }

    /// B1–B8 (D2-4b), am Gate gemessen und nicht aus dem Modell abgeleitet.
    mutating func checkResumeInvariants(symbol: RefSymbol, before: PlaybackRunGate, observed: [RefTok]) {
        let runChanged = before.current != gate.current
        if runChanged { (haltEligible, stuckRestarts) = (false, 0) }
        let hasResync = observed.contains(.resync)
        let hasReopen = observed.contains(.reopen)
        // B5: Das Profil bestimmt das Gegenmittel.
        if hasResync { check(resume == .seekBack, "B5: Sprung bei Profil „neu öffnen“") }
        if hasReopen { check(resume == .reopen, "B5: Neuöffnen bei Profil „Sprung“") }
        // B7 (Gate-Teil): Die Stelle wird vor dem Pausenbefehl eingefroren, nie im Übernahmelauf und nie nach der Reife.
        if let index = observed.firstIndex(of: .capture) {
            let next = observed.dropFirst(index + 1).first
            check(next == .sendPause || next == .pubPaused, "B7: Einfrieren nicht vor dem Pausenbefehl")
            check(!before.takeoverRun && !before.runMatured, "B7: Einfrieren im Übernahmelauf oder nach der Reife")
        }
        if observed.contains(.sendPause), !before.takeoverRun, !before.runMatured {
            check(observed.contains(.capture), "B7: Pausenbefehl ohne Einfrieren")
        }
        // B6: Stufe 3 im Nicht-Übernahmelauf nur nach einem Gegenmittel dieses Laufs, höchstens einmal.
        if observed.contains(.stuckRetry), !before.takeoverRun {
            stuckRestarts += 1
            check(before.heldRemedyPending && stuckRestarts <= 1, "B6: Stufe 3 ohne Gegenmittel oder zum zweiten Mal")
        }
        if hasResync || hasReopen {
            // B2: je echtem Halt höchstens eines, und nur nach einem an VLC gegangenen Pausenbefehl oder einem Selbstanhalten.
            check(haltEligible, "B2: Gegenmittel ohne Halt oder zum zweiten Mal im selben Halt")
            check(!before.runMatured, "B3: Gegenmittel nach der Reife")
            check(!gate.takeoverRun && !observed.contains(.rewind), "B1/D12: Gegenmittel im Übernahmelauf")
            check(!gate.pauseWished, "B8: Gegenmittel unter Pausenwunsch")
            haltEligible = false
            remedyCount += 1
        }
        if hasResync, let index = observed.firstIndex(of: .resync) {
            // B1: unmittelbar vor `sendPlay`, oder allein direkt nach einem unaufgeforderten Roh-`Playing` und vor jedem „spielt“.
            let next = observed.dropFirst(index + 1).first
            let beforePlay = next == .sendPlay
            let afterSpontaneous = symbol == .rawPlaying && !observed[..<index].contains(.pubPlaying) && !observed.contains(.sendPlay)
            check(beforePlay || afterSpontaneous, "B1: Sprung nicht vor sendPlay und nicht nach spontanem Playing")
        }
        if hasReopen {
            // B4: Das Neuöffnen ersetzt genau das `sendPlay`; für den ersetzten Lauf gibt es weder „spielt“ noch Uhr.
            check(!observed.contains(.sendPlay) && !observed.contains(.pubPlaying) && !observed.contains(.clockStart), "B4: Neuöffnen mit Play oder Freigabe")
        }
        if observed.contains(.sendPause) || (gate.selfHalted && !before.selfHalted) { haltEligible = true }
    }

    /// A1–A5 (B-930 D2-4), am Gate gemessen und nicht aus dem Modell abgeleitet.
    mutating func checkHeldStartInvariants(
        symbol: RefSymbol, orders: [PlaybackRunGate.Order], observed: [RefTok], previous: RefModel
    ) {
        let samples: [RefSymbol] = [.evFlow, .evStuck, .evFlowNoVideo]
        // A1 (Start-Rücksprung) prüft `startOrders` im Test; hier gilt A2: über den Start hinaus höchstens ein weiterer Rücksprung je
        // Übernahmelauf; nie bei Haltezustand, offenem Urteil oder im Neuansatz-Lauf.
        if let index = observed.firstIndex(of: .rewind) {
            rewindCount += 1
            check(rewindCount <= 1, "A2: zweiter Rücksprung")
            check(isTakeover && gate.takeoverRun, "A2: Rücksprung außerhalb des Übernahmelaufs")
            let resumes = observed.indices.contains(index + 1) && observed[index + 1] == .sendPlay
            if !resumes { check(!gate.pauseWished && !gate.selfHalted && gate.isRunning, "A2: Rücksprung im Haltezustand") }
            // A3: Der Rücksprung selbst gibt nichts frei (Ton, „spielt“, Uhr stammen nur aus ohnehin erlaubten Aufträgen).
            if samples.contains(symbol) {
                check(!observed.contains(.mute(false)) && !observed.contains(.pubPlaying) && !observed.contains(.clockStart),
                      "A3: Rücksprung gibt frei")
            }
        }
        // A4: Der Beweis schreitet nur in zählbaren Proben fort.
        let countable = previous.started && previous.vlcPlaying && !previous.vlcHalted && !previous.wish
            && !previous.selfHalt && !previous.seekPending && symbol != .evFlowNoVideo
        if samples.contains(symbol), previous.proofLive, !countable {
            check(gate.pictureProof == HeldStartPictureProof(), "A4: unzählbare Probe hat den Beweis fortgeschrieben")
        }
        // A5: Die Bildfreigabe einer Übernahme gibt es höchstens einmal je Lauf und erst nach dem eigenen Bild.
        if observed.contains(.releasePicture) {
            releaseCount += 1
            check(releaseCount <= 1, "A5: zweite Bildfreigabe im Lauf")
            if isTakeover { check(gate.ownPictureShown, "A5: Bildfreigabe ohne eigenes Bild") }
        }
    }

    mutating func compareQueries() {
        guard model.alive, let current = gate.current else { return }
        check(gate.runMatured == model.matured, "Reife")
        check(gate.heldRemedyPending == model.remedyPending, "Gegenmittel offen")
        check(gate.needsHeldRemedy == model.needsRemedy, "Prädikat needsHeldRemedy")
        check((gate.reopenGrants > 0) == model.reopenGrant, "Erlaubnis zum Neuöffnen")
        check(gate.permits(.publishPlaying, for: current) == model.canPublishPlaying, "permits(.publishPlaying)")
        check(gate.permits(.anchorWallClock, for: current) == (!model.wish && !model.selfHalt && model.stage == .none),
              "permits(.anchorWallClock)")
        check(gate.permits(.audible, for: current) == !model.audioHeld, "permits(.audible)")
        check(gate.audioHeld == model.audioHeld, "audioHeld")
        check(gate.playbackReleased == model.freeToPlay, "playbackReleased")
        check(gate.selfHalted == model.selfHalt, "selfHalted")
        check((gate.ledger.openPause != nil) == (model.entry != .none), "Eintrag offen")
        check(gate.ledger.openPause?.overtaken == (model.entry == .overtaken ? true : model.entry == .open ? false : nil), "Eintrag überholt")
        check(gate.consentOpen == model.asked, "Anfrage offen")
        let gateStage: RefModel.Stage = switch gate.handoff {
        case .none: .none
        case .open(_, .awaitingPicture): .picture
        case .open(_, .awaitingConsent): .consent
        }
        let expectedStage = model.stage
        check(gateStage == expectedStage, "Stufe \(gateStage) statt \(expectedStage)")
    }}
