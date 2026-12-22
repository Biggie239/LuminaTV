import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **Raster-Speicher unter der einen Annahme** (B-905 PR 5d, Fix-Plan Alphabet Z R2, R6, R7, R9, R10): Fehler, Pausen und
/// Paketfolgen eines Sammelauftrags. Hilfsmittel (`makeFixture`, `lookup`, `waitUntil`, Leser) stammen aus
/// `EPGGridViewStoreCheckedReadHostedTests`; alle Warteschleifen haben einen Zeitdeckel.
extension EPGGridViewStoreCheckedReadHostedTests {
    private func lanes(_ count: Int) throws -> [EPGGridViewStore.Lookup] {
        try (0..<count).map { try lookup("doku.lane\($0)") }
    }

    /// T-R1 (R6): Ein Auftrag, der abgebrochen wurde, setzt bei einem gewöhnlichen Fehler weder `.failed` noch plant er einen
    /// Wiederholungsauftrag noch invalidiert er — ohne und mit Veröffentlichung.
    @Test(arguments: [false, true])
    func aCancelledGridLoadWithAnOrdinaryErrorSetsNothing(withPublication: Bool) async throws {
        let fx = try makeFixture(enforced: true, batchDelay: .seconds(30))
        let lane = try lookup()
        await fx.reader.holdTheNextAnswerThenFail()
        fx.store.laneAppeared(lane)
        let task = Task { @MainActor in await fx.store.flush() }
        #expect(await waitUntil { await fx.reader.isHolding })
        task.cancel()
        if withPublication { fx.epoch.bump() }
        let epochBefore = fx.store.epoch
        await fx.reader.release()
        await task.value
        #expect(fx.store.box(for: lane).state == .notLoaded, "nie `.failed`")
        #expect(fx.store.epoch == epochBefore, "keine Invalidierung")
        try? await Task.sleep(for: .milliseconds(150)) // länger als die Wiederholungsfrist des Aufbaus
        #expect(fx.store.box(for: lane).state == .notLoaded)
        #expect(await fx.reader.calls.count == 1, "kein Wiederholungsauftrag, kein zweiter Leseaufruf")
    }

    /// T-R2 (R7): Ein Fehler im pausierten Raster setzt nichts; das Fortsetzen liest neu.
    @Test func aPausedGridLoadWithAnErrorSetsNothingAndResumeReadsAgain() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.holdTheNextAnswerThenFail()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { await fx.reader.isHolding })
        fx.store.suspend()
        await fx.reader.release()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(fx.store.box(for: lane).state == .notLoaded, "pausiert: kein `.failed`")
        fx.store.resume()
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        #expect(await fx.reader.calls.count == 2)
    }

    /// T-R3 (R2): Ein ersetzter Sammelauftrag startet sein nächstes Paket nicht mehr — Abbruch, Veröffentlichung, Ankerwechsel, Pause.
    @Test(arguments: ["cancel", "publication", "anchor", "pause"])
    func aReplacedBatchOrderNeverStartsItsNextPacket(how: String) async throws {
        let clock = GridTestClock(Date.now)
        let fx = try makeFixture(clock: clock, enforced: true, batchDelay: .seconds(30))
        let all = try lanes(33)
        await fx.reader.holdNextAnswer()
        for lane in all { fx.store.laneAppeared(lane) }
        let task = Task { @MainActor in await fx.store.flush() }
        #expect(await waitUntil { await fx.reader.isHolding })
        switch how {
        case "cancel": task.cancel()
        case "publication":
            fx.epoch.bump()
            fx.store.publicationChanged()
        case "anchor":
            clock.now = fx.store.anchor.addingTimeInterval(61 * 60)
            fx.store.refreshAnchorIfNeeded()
        default: fx.store.suspend()
        }
        await fx.reader.release()
        await task.value
        #expect(await fx.reader.calls.count == 1, "nur das gehaltene erste Paket wurde je gelesen (\(how))")
    }

    /// T-R4 (R2): Die neue Reihenfolge nach einem Ereignis liest jede Spur genau einmal.
    @Test func theNewBatchOrderReadsEveryLaneOnce() async throws {
        let fx = try makeFixture(enforced: true)
        let all = try lanes(33)
        await fx.reader.holdNextAnswer()
        for lane in all { fx.store.laneAppeared(lane) }
        #expect(await waitUntil { await fx.reader.isHolding })
        fx.epoch.bump()
        fx.store.publicationChanged() // ersetzt den Sammelauftrag; die neue Reihenfolge reiht alle sichtbaren Spuren ein
        #expect(await waitUntil { all.allSatisfy { isLoaded(fx.store.box(for: $0).state) } })
        await fx.reader.release()
        try? await Task.sleep(for: .milliseconds(60))
        let calls = await fx.reader.calls
        let later = calls.dropFirst().flatMap { $0 }
        #expect(later.count == 33 && Set(later).count == 33, "jede Spur genau einmal in der neuen Reihenfolge")
        #expect(all.allSatisfy { isLoaded(fx.store.box(for: $0).state) })
    }

    /// T-R5 (R10): Ein Wiederholungsauftrag, der im pausierten Speicher aufwacht, tut nichts und gibt seinen Griff frei;
    /// das Fortsetzen liest die gescheiterte Spur neu.
    @Test func aRetryWakingWhilePausedDoesNothing() async throws {
        let fx = try makeFixture(enforced: true, retryDelay: .milliseconds(80))
        let lane = try lookup()
        await fx.reader.failNext(1)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { fx.store.box(for: lane).state == .failed })
        fx.store.suspend()
        try? await Task.sleep(for: .milliseconds(200)) // der Wiederholungsauftrag wacht pausiert auf
        #expect(await fx.reader.calls.count == 1, "pausiert: kein Leseaufruf")
        fx.store.resume()
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        #expect(await fx.reader.calls.count == 2)
    }

    /// T-R6 (R4): Ein Erfolg, der ein noch nicht verarbeitetes Ereignis überquert hat, meldet es genau einmal nach.
    @Test func anOverrunReturnReportsTheEventOnlyOnce() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.holdNextAnswer()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { await fx.reader.isHolding })
        let epochBefore = fx.store.epoch
        fx.epoch.bump() // Ereignis gesendet, vom Abo noch nicht verarbeitet
        await fx.reader.release()
        #expect(await waitUntil { fx.store.epoch == epochBefore + 1 && isLoaded(fx.store.box(for: lane).state) })
        fx.store.publicationChanged() // das Abo meldet dasselbe Ereignis jetzt noch einmal: nichts mehr zu tun
        #expect(fx.store.epoch == epochBefore + 1)
        #expect(await fx.reader.calls.count == 2)
    }
}

/// Die Rücklauf-Tests (eigene Erweiterung: Typlänge der Suite).
extension EPGGridViewStoreCheckedReadHostedTests {
    /// V-15: Die Spur wurde unter Fassung A aufgelöst, die Beschreibung wird unter B gelesen: nicht „keine
    /// Beschreibung“, sondern verworfen; die Spur wird neu aufgelöst, danach liest das Blatt neu.
    @Test func aDescriptionReadUnderAnotherVersionIsDiscardedAndTheLaneIsResolvedAgain() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.overrideDescriptionVersion(Self.otherVersion)
        let epochBefore = fx.store.epoch
        let revisionBefore = fx.store.descriptionRevision
        let result = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(result.outcome == .discarded)
        #expect(fx.store.acceptedState(result) == nil)
        #expect(fx.store.epoch > epochBefore, "die veraltete Spur wird neu aufgelöst")
        // Nach dem Neuladen der Spur weckt der Speicher das Blatt (neue Aufgabenkennung) und die Beschreibung stimmt.
        #expect(await waitUntil { fx.store.descriptionRevision > revisionBefore })
        await fx.reader.overrideDescriptionVersion(nil)
        let again = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(fx.store.acceptedState(again) == EPGDescriptionState.text("Läuft gerade"))
    }

    /// Zuweisung: Auswahlwechsel, Veröffentlichung nach der Rückgabe und Abbruch nehmen ein Ergebnis zurück;
    /// geschlossen gilt jedes Ergebnis wie bisher.
    @Test func acceptedStateRejectsASupersededOrOverrunOrCancelledResult() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })

        let first = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(fx.store.acceptedState(first) == EPGDescriptionState.text("Läuft gerade"))
        let second = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(fx.store.acceptedState(first) == nil, "Auswahlwechsel: die ältere Anfrage weist nicht zu")
        #expect(fx.store.acceptedState(second) != nil)
        fx.epoch.bump() // Veröffentlichung nach Rückgabe der Antwort, vor der Zuweisung
        #expect(fx.store.acceptedState(second) == nil)

        let fresh = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return fx.store.acceptedState(fresh)
        }
        #expect(await cancelled.value == nil, "ein abgebrochener Auftrag weist nichts zu")
    }

    @Test func closedGateAcceptedStateIgnoresEverything() async throws {
        let fx = try makeFixture(enforced: false)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let first = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        _ = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        fx.epoch.bump()
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return fx.store.acceptedState(first)
        }
        #expect(await cancelled.value == EPGDescriptionState.text("Läuft gerade"))
    }

    /// V-22: Ein Ereignis erreicht auch ein vollständig geladenes, sichtbares Raster ohne laufende Lesung,
    /// ohne Layoutwechsel und ohne Neuerscheinen.
    @Test func aVisibleGridReloadsAfterAnEventWithoutAnyRead() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let epochBefore = fx.store.epoch
        fx.epoch.bump() // Ereignis gesendet, das Raster hat nichts gelesen
        fx.store.publicationChanged()
        #expect(fx.store.epoch > epochBefore)
        #expect(await waitUntil { await fx.reader.calls.count == 2 && isLoaded(fx.store.box(for: lane).state) })
        // Ohne neues Ereignis ändert ein weiterer Aufruf nichts.
        let settled = fx.store.epoch
        fx.store.publicationChanged()
        #expect(fx.store.epoch == settled)
    }

    @Test func closedGateGridIgnoresAnEventNotification() async throws {
        let fx = try makeFixture(enforced: false)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let epochBefore = fx.store.epoch
        fx.epoch.bump()
        fx.store.publicationChanged()
        #expect(fx.store.epoch == epochBefore)
    }

    /// Raster-Seite: Eine verspätete Lesung mit älterer Fassung invalidiert ein Raster der neueren nicht.
    @Test func aLateReadOfAnOlderVersionNeverInvalidatesANewerGrid() async throws {
        let fx = try makeFixture(enforced: true)
        let (first, second) = try (lookup(), lookup("doku.two"))
        await fx.reader.overrideVersion(EPGReadVersion(stores: []))
        await fx.reader.holdNextAnswer()
        fx.store.laneAppeared(first)
        #expect(await waitUntil { await fx.reader.isHolding })
        await fx.reader.overrideVersion(Self.otherVersion)
        fx.store.laneAppeared(second)
        #expect(await waitUntil { isLoaded(fx.store.box(for: second).state) })
        let epochBefore = fx.store.epoch
        await fx.reader.release()
        #expect(await waitUntil { isLoaded(fx.store.box(for: first).state) })
        #expect(fx.store.epoch == epochBefore, "der Nachzügler hat nichts invalidiert")
        #expect(isLoaded(fx.store.box(for: second).state))
    }

    // MARK: Überholte Beschreibungen, alte Wiederholungsaufträge, Fassungsordnung

    private static let versionOld = EPGReadVersion(stores: [])

    /// Eine überholte Beschreibung (andere Anfrage, Veröffentlichung dazwischen) leert das frisch geladene Raster nicht.
    @Test func anOvertakenDescriptionNeverInvalidatesTheFreshGrid() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.overrideVersion(Self.versionOld)
        await fx.reader.overrideDescriptionVersion(Self.versionOld)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.holdTheNextDescription()
        let held = Task { await fx.store.programmeDescription(for: lane, programme: programme(fx)) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })

        // B wird veröffentlicht; die Spur lädt unter B neu, eine neue Beschreibung wird übernommen.
        await fx.reader.overrideVersion(Self.otherVersion)
        await fx.reader.overrideDescriptionVersion(Self.otherVersion)
        fx.epoch.bump()
        fx.store.publicationChanged()
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) && fx.store.descriptionRevision >= 0 })
        let fresh = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(fx.store.acceptedState(fresh) == EPGDescriptionState.text("Läuft gerade"))
        let epochAfter = fx.store.epoch

        await fx.reader.release()
        let overtaken = await held.value
        #expect(fx.store.acceptedState(overtaken) == nil)
        #expect(fx.store.epoch == epochAfter, "die überholte Beschreibung hat nichts invalidiert")
        #expect(isLoaded(fx.store.box(for: lane).state))
    }

    @Test func aCancelledDescriptionNeverInvalidatesTheGrid() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.overrideVersion(Self.versionOld)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.overrideDescriptionVersion(Self.otherVersion) // läse unter einer anderen Fassung
        await fx.reader.holdTheNextDescription()
        let held = Task { await fx.store.programmeDescription(for: lane, programme: programme(fx)) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        held.cancel()
        let epochBefore = fx.store.epoch
        await fx.reader.release()
        let result = await held.value
        #expect(result.outcome == .discarded)
        #expect(fx.store.epoch == epochBefore, "ein abgebrochenes Blatt invalidiert nichts")
    }

    /// Ein alter Wiederholungsauftrag wirkt nicht auf den Rasterstand, der nach dem Ereignis neu geladen wurde.
    @Test func anOldRetryNeverInvalidatesTheGridReloadedAfterAnEvent() async throws {
        let fx = try makeFixture(enforced: true, retryDelay: .milliseconds(120))
        let lane = try lookup()
        await fx.reader.failNext(1)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { fx.store.box(for: lane).state == .failed })
        fx.epoch.bump()
        fx.store.publicationChanged() // Ereignis sofort verarbeitet
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let epochAfter = fx.store.epoch
        let callsAfter = await fx.reader.calls.count
        try? await Task.sleep(for: .milliseconds(300)) // der alte Timer läuft ab
        #expect(fx.store.epoch == epochAfter, "derselbe Rasterstand")
        #expect(await fx.reader.calls.count == callsAfter, "kein zusätzlicher Leseaufruf")
    }

    /// Raster-Seite: Die Fassungsordnung hängt nicht an der Startreihenfolge.
    @Test func theGridVersionOrderDoesNotDependOnTheStartOrder() async throws {
        let fx = try makeFixture(enforced: true)
        let (first, second) = try (lookup(), lookup("doku.two"))
        await fx.reader.holdTheNextReadBeforeReading()
        fx.store.laneAppeared(first) // Lesung 1 startet zuerst, wartet vor dem Lesen
        #expect(await waitUntil { await fx.reader.isHoldingBefore })
        await fx.reader.overrideVersion(Self.versionOld) // Lesung 2 liest A …
        await fx.reader.holdNextAnswer() // … und hält ihre Antwort
        fx.store.laneAppeared(second)
        #expect(await waitUntil { await fx.reader.isHolding })
        await fx.reader.overrideVersion(Self.otherVersion) // Bestand wechselt auf B; Lesung 1 liest B
        await fx.reader.releaseBefore()
        #expect(await waitUntil { isLoaded(fx.store.box(for: first).state) })
        let epochBefore = fx.store.epoch
        await fx.reader.release() // Antwort 2 (A) trifft danach ein
        #expect(await waitUntil { isLoaded(fx.store.box(for: second).state) })
        #expect(fx.store.epoch == epochBefore, "die ältere Fassung hat B nicht invalidiert")
        #expect(isLoaded(fx.store.box(for: first).state))
    }

    /// Rücklauf-Liste Raster, abgebrochener Auftrag: Eine fertige Antwort wird weder geschrieben noch löst sie etwas aus.
    @Test func aCancelledGridLoadWritesAndTriggersNothing() async throws {
        let fx = try makeFixture(enforced: true, batchDelay: .seconds(30)) // der Sammelauftrag feuert nicht von selbst
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        let epochBefore = fx.store.epoch
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await fx.store.flush()
        }
        await cancelled.value
        #expect(await fx.reader.calls.isEmpty, "ein abgebrochener Sammelauftrag startet auch das erste Paket nicht")
        #expect(fx.store.box(for: lane).state == .notLoaded, "und schreibt nichts")
        #expect(fx.store.epoch == epochBefore, "und nichts invalidiert")
    }
}

extension EPGGridViewStoreCheckedReadHostedTests {
    private func infoItem(_ fx: Fixture, withLookup: Bool = true) throws -> EPGGridInfoItem {
        let channel = CachedChannelSnapshot(streamID: "s-doku", name: "Sender doku.one", kind: .live, sourceID: UUID())
        let row = EPGGridRow(id: "0|\(channel.id)", channel: channel, windowIndex: 0, lookup: withLookup ? try lookup() : nil)
        return EPGGridInfoItem(row: row, programme: programme(fx))
    }

    /// V-15: Der eine Zuweisungsweg beider Info-Blätter (`EPGDescriptionState.load`) weist nur zu, was die
    /// Annahme besteht. Beide Blätter rufen genau diese Funktion (`grep` im PR): Überholte, abgebrochene und verworfene Rückläufe
    /// ergeben `nil`, ohne Sendeschlüssel „keine Beschreibung“.
    @Test func theSharedAssignmentPathAssignsOnlyAcceptedResults() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let item = try infoItem(fx)
        #expect(await EPGDescriptionState.load(for: item, from: fx.store) == EPGDescriptionState.text("Läuft gerade"))
        #expect(await EPGDescriptionState.load(for: try infoItem(fx, withLookup: false), from: fx.store) == EPGDescriptionState.none)

        // Überholt: Eine jüngere Anfrage startet, während die erste auf ihren Rücklauf wartet.
        await fx.reader.holdTheNextDescription()
        let older = Task { await EPGDescriptionState.load(for: item, from: fx.store) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        _ = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        await fx.reader.release()
        #expect(await older.value == nil, "der überholte Rücklauf weist nichts zu")

        // Abgebrochen: Der Auftrag wird beendet, während er wartet.
        await fx.reader.holdTheNextDescription()
        let cancelled = Task { await EPGDescriptionState.load(for: item, from: fx.store) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        cancelled.cancel()
        await fx.reader.release()
        #expect(await cancelled.value == nil, "ein abgebrochener Auftrag weist nichts zu")
    }

    @Test func theSharedAssignmentPathClosedAssignsLikeTheBase() async throws {
        let fx = try makeFixture(enforced: false)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let item = try infoItem(fx)
        await fx.reader.holdTheNextDescription()
        let older = Task { await EPGDescriptionState.load(for: item, from: fx.store) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        _ = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        await fx.reader.release()
        #expect(await older.value == EPGDescriptionState.text("Läuft gerade"), "geschlossen gilt jedes Ergebnis wie bisher")
    }
}
