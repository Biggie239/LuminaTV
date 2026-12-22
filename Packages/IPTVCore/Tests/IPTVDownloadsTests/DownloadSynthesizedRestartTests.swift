import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Pflicht-Neustart-Regel für synthetisierte Adressen (B-676, ADR 0004).
///
/// **Warum sie eine Pflicht ist und keine Optimierung:** Eine selbst synthetisierte IPv6-Adresse
/// entsteht aus dem NAT64-Präfix genau des Netzes, in dem sie gebildet wurde. Verlässt das Gerät
/// dieses Netz, zeigt sie ins Leere — und der Systemdienst meldet darüber **nichts**. Ohne diese
/// Regel entstünde beim Wechsel ins WLAN derselbe stumme Hänger, den der Heilweg gerade beseitigt
/// hat, nur andersherum.
@Suite struct DownloadSynthesizedRestartTests {

    // MARK: - Die Marke gehört dem laufenden Versuch

    @Test func theStartRecordsWhichAddressFormItUsed() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let attemptID = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attemptID), to: row.id)

        // Die Adressform steht schon VOR dem Systemauftrag an der Zeile — nur so übersteht sie
        // einen Absturz im Fenster bis zum Startvermerk.
        let marked = try await harness.registry.apply(
            .startWillUseSynthesizedAddress(attemptID: attemptID), to: row.id
        )
        #expect(marked.snapshot?.cellularSynthesized == true)
        // Kein Adressinhalt, nur der Wahrheitswert — ADR 0002 bleibt gewahrt.
        #expect(marked.snapshot?.status == .preparing)

        let started = try await harness.registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: nil), to: row.id
        )
        #expect(started.snapshot?.status == .downloading)
        #expect(started.snapshot?.cellularSynthesized == true)
    }

    @Test func theMarkerDiesWithItsAttempt() async throws {
        // Nachbedingung statt Aufräumregel: Jeder Zustand ohne Versuchskennung löscht sie. Sonst
        // behauptete eine ruhende Zeile eine Adressform, die zu keinem Auftrag mehr gehört — und
        // die Neustart-Regel feuerte gegen ein Phantom.
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let attemptID = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await harness.registry.apply(
            .startWillUseSynthesizedAddress(attemptID: attemptID), to: row.id
        )

        let failed = try await harness.registry.apply(
            .transferFailed(attemptID: attemptID, reason: .timedOut), to: row.id
        )
        #expect(failed.snapshot?.status == .failed)
        #expect(failed.snapshot?.cellularSynthesized == false)
    }

    // MARK: - Der Wechsel ins WLAN verlangt einen Lebensbeweis (B-735)

    /// Namensliste dieser Marke (Plan B-735 §8): dreizehn Zusagen, gegen die der Diff gehalten wird.
    /// 1. `switchingToWiFiDoesNotImmediatelyPreemptALiveSynthesizedTransfer`
    /// 2. `aSilentSynthesizedTransferIsPreemptedAfterTheWatchExpires`
    /// 3. `aGrowingSynthesizedTransferSurvivesTheWatchAndIsRearmed`
    /// 4. `flippingAwayFromUnrestrictedBeforeExpirySparesTheTransfer`
    /// 5. `aTerminalEventDisarmsTheWatch`
    /// 6. `aRawTransferSurvivesTheSameSwitch`
    /// 7. `anUnreadableRowRearmsTheWatchInsteadOfAbandoningIt`
    /// 8. `aNetworkFlipDuringCancellationSparesTheSynthesizedTransfer`
    /// 9. `aRoundTripDuringCancellationRearmsTheWatch`
    /// 10. `aWithdrawnPreemptionAfterAnUnreadableInventoryRearmsTheWatch`
    /// 11. `aStaleTerminalEventDoesNotInvalidateTheActiveCancelPermit`
    /// 12. `aStaleWatchCallbackDoesNotConsumeTheReplacement`
    /// 13. `aCoalescedRoundTripDuringCancellationInvalidatesThePermit`

    @Test func switchingToWiFiDoesNotImmediatelyPreemptALiveSynthesizedTransfer() async throws {
        // Der belegte Verlust (B-735): Die App verdrängte binnen Millisekunden selbst, sobald WLAN
        // dazukam — 400 MB, später 4 GB, weil die Verbindung BESSER geworden war. Ein liefernder
        // Transfer darf den Wechsel überleben; die Pflicht-Neustart-Regel gilt erst nach Stille.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)

        await harness.coordinator.networkClassChanged(.unrestricted)

        let running = try #require(try await harness.snapshot(rowID))
        #expect(running.currentAttemptID == synthesized)
        #expect(running.status == .downloading)
        #expect(running.cellularSynthesized)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
        #expect(harness.deadlines.pendingCount >= 1)
        #expect(harness.deadlines.lastArmedDuration == DownloadPolicy.synthesizedPathWatchTimeout)
    }

    @Test func aSilentSynthesizedTransferIsPreemptedAfterTheWatchExpires() async throws {
        // Stehen die Bytes, ist die Adresse tot: Dann — und erst dann — nimmt die bestehende
        // Verdrängungstür den Roh-Neustart. Der Wartende ist dieser Auftrag selbst.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)

        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.deadlines.fire()

        await waitUntil("Der stumme synthetisierte Versuch ist verdrängt und roh neu gestartet") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
        let restarted = try #require(try await harness.snapshot(rowID))
        #expect(restarted.cellularSynthesized == false)
    }

    @Test func aGrowingSynthesizedTransferSurvivesTheWatchAndIsRearmed() async throws {
        // Bytes über der Basislinie sind der Lebensbeweis. Die Frist wird mit neuer Basislinie
        // erneut geschärft — ein einmaliges „es kam etwas" darf die Überwachung nicht beenden,
        // sonst liefe ein später verstummter Transfer in die 24-Stunden-Frist.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.transport.setReceivedByteCount(401_000_000, for: synthesized)

        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(rowID))
        #expect(running.currentAttemptID == synthesized)
        #expect(running.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
        #expect(harness.deadlines.pendingCount >= 1)
    }

    @Test func flippingAwayFromUnrestrictedBeforeExpirySparesTheTransfer() async throws {
        // Ein Fristablauf aus einer beendeten Netz-Epoche darf nichts anfassen: Die synthetisierte
        // Adresse kann im teuren Netz ihrer Entstehung weiterliefern.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(4_096, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        // **Seit B-735 PR 2 schärft die Rückkehr auf `expensive` mit vorhandenem Bestand
        // zusätzlich die Fortschritts-Frist (S2), mit dem Stand von eben als Basislinie.** Damit
        // dieser Fristablauf weiterhin nur die beendete Epoche der SYNTHESE-Frist beweist und
        // nicht zufällig einen echten Stillstand der NEUEN Fortschritts-Frist simuliert, muss der
        // Bestand vor dem Ablauf sichtbar gewachsen sein — genau das, was ein liefernder Transfer
        // in der wirklichen Minute täte.
        await harness.transport.setReceivedByteCount(5_120, for: synthesized)
        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(rowID))
        #expect(running.currentAttemptID == synthesized)
        #expect(running.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
    }

    @Test func aNetworkFlipDuringCancellationSparesTheSynthesizedTransfer() async throws {
        // Die Überwachung ist beim Ablauf schon entnommen. Zwischen
        // gespeicherter Absicht und bedingtem Abbruch gibt der Aktor frei — der Transport steht
        // in der Warteschlange seiner Delegate-Reihe. Kippt das Netz in dieser Lücke zurück auf
        // Mobilfunk, gilt die synthetisierte Adresse wieder, und ein Abbruch allein nach
        // Byte-Stand vernichtet den Fortschritt. Die Netzlage muss bis in denselben Block
        // gehören, der auch den Byte-Stand liest.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }
        await harness.coordinator.networkClassChanged(.expensive)
        await gate.open()
        await firing.value

        let running = try #require(try await harness.snapshot(rowID))
        #expect(running.currentAttemptID == synthesized)
        #expect(running.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
    }

    @Test func aStaleTerminalEventDoesNotInvalidateTheActiveCancelPermit() async throws {
        // Während der bedingte Abbruch auf der Delegate-Reihe wartet,
        // kann die Abschlussmeldung eines fremden, gehaltenen Auftrags eintreffen. Die Erlaubnis
        // gehört dem laufenden Versuch — eine fremde Kennung darf sie nicht ungültig machen,
        // sonst verschiebt sich der Neustart eines wirklich stillen Transfers um eine weitere Minute.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }
        harness.transport.emit(.transferFailed(attemptID: UUID(), reason: .timedOut))
        await gate.open()
        await firing.value

        await waitUntil("Der stille synthetisierte Versuch ist trotz der Fremdmeldung verdrängt") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aRoundTripDuringCancellationRearmsTheWatch() async throws {
        // Weg vom WLAN und wieder zurück, während der Abbruch noch
        // in der Warteschlange steht. Die Erlaubnis ist verbraucht, die Überwachung schon
        // entnommen, und beide Scheduler-Durchläufe sahen die Zeile auf `preempting` — also
        // schärften sie nichts. Nach der Rücknahme muss die Frist wieder stehen, sonst läuft
        // ein stiller Transfer in die 24-Stunden-Grenze.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }
        await harness.coordinator.networkClassChanged(.expensive)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await gate.open()
        await firing.value

        let stillRunning = try #require(try await harness.snapshot(rowID))
        #expect(stillRunning.currentAttemptID == synthesized)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)

        // Die Erste-Byte-Frist auf dem teuren Pfad kann als Rest stehen. Nur eine neu
        // geschärfte Fortschritts-Frist verdrängt den stillen Transfer beim nächsten Ablauf.
        await harness.deadlines.fire()
        await waitUntil("Der stille Transfer wird nach dem Rundlauf verdrängt") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aCoalescedRoundTripDuringCancellationInvalidatesThePermit() async throws {
        // Zwei Pfadmeldungen (WLAN → Mobilfunk → WLAN) können in der
        // Box stehen, bevor der Koordinator einmal liest. Er sieht eine überschrittene Grenze,
        // aber denselben Endwert. Ohne Entschärfen an jeder Grenze bleibt die in-flight
        // Erlaubnis gültig, und der bedingte Abbruch tötet den Transfer, obwohl seine Epoche
        // vorbei ist. Die Netzlage muss über die Box laufen — `networkClassChanged` fällt nicht
        // zusammen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift beim ERSTEN Start, wenn das Netz ein NAT64-Präfix
        // anbietet — kein roher Vorlauf und kein Fristablauf mehr nötig, um an den synthetisierten
        // Zustand zu kommen, gegen den dieser Test die Koaleszenz prüft.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: "http://203.0.113.7:15001/f.mkv")
        ])
        await harness.synthesizer.setResult("64:ff9b::cb00:7107")
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.expensive)
        await harness.coordinator.schedulePass()
        await waitUntil("Der Heilversuch läuft mit übersetzter Adresse") {
            (try? await harness.snapshot(row.id))?.cellularSynthesized == true
        }
        let synthesized = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.observeNetworkClass(.unrestricted)

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }
        harness.networkSource.record(.expensive)
        harness.networkSource.record(.unrestricted)
        await harness.coordinator.refreshNetworkClass()
        await gate.open()
        await firing.value

        let stillRunning = try #require(try await harness.snapshot(row.id))
        #expect(stillRunning.currentAttemptID == synthesized)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)

        await harness.deadlines.fire()
        await waitUntil("Der stille Transfer wird nach dem zusammengefallenen Rundlauf verdrängt") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aWithdrawnPreemptionAfterAnUnreadableInventoryRearmsTheWatch() async throws {
        // Die Überwachung ist beim Ablauf schon entnommen. Die Absicht
        // steht, das anschließende Zweitlesen des Bestands scheitert vorübergehend, die Absicht
        // wird zurückgenommen — und ohne erneutes Schärfen läuft der stille Transfer in die
        // 24-Stunden-Grenze. Ein Lesefehler ist keine Aussage über den Transfer.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.registry.failNextAllReads(1)

        await harness.deadlines.fire()

        let stillRunning = try #require(try await harness.snapshot(rowID))
        #expect(stillRunning.currentAttemptID == synthesized)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)

        await harness.deadlines.fire()
        await waitUntil("Der stille Transfer wird nach dem Lesefehler verdrängt") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aStaleWatchCallbackDoesNotConsumeTheReplacement() async throws {
        // Der Schlaf der alten Frist ist vorbei, der Callback steht vor
        // dem Aktor. Ein Rundlauf räumt den Griff und schärft einen Nachfolger. Ohne eigene
        // Kennung nimmt der verspätete Callback den Nachfolger aus der Map und bewertet dessen
        // frische Basislinie sofort — ein liefernder Transfer stürbe ohne die zugesagte Minute.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)

        let stale = harness.deadlines.detachPending()
        #expect(stale.isEmpty == false)

        await harness.coordinator.networkClassChanged(.expensive)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.deadlines.fireDetached(stale)

        let stillRunning = try #require(try await harness.snapshot(rowID))
        #expect(stillRunning.currentAttemptID == synthesized)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
        #expect(harness.deadlines.pendingCount >= 1)
        #expect(harness.deadlines.lastArmedDuration == DownloadPolicy.synthesizedPathWatchTimeout)

        await harness.deadlines.fire()
        await waitUntil("Der stille Transfer wird nach der neuen Frist verdrängt") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aTerminalEventDisarmsTheWatch() async throws {
        // Sonst feuerte ein verwaister Griff gegen den Nachfolger.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(on: harness)
        await harness.transport.setReceivedByteCount(4_096, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)

        harness.transport.emit(.transferFailed(attemptID: synthesized, reason: .timedOut))
        await waitUntil("Der synthetisierte Versuch ist beendet") {
            (try? await harness.snapshot(rowID))?.currentAttemptID != synthesized
        }
        let successor = try await harness.snapshot(rowID)?.currentAttemptID
        await harness.deadlines.fire()

        if let successor {
            #expect(await harness.transport.cancelledAttempts.contains(successor) == false)
        }
    }

    @Test func anUnreadableRowRearmsTheWatchInsteadOfAbandoningIt() async throws {
        // Läuft die Minute ab und die Zeile lässt sich gerade nicht lesen,
        // ist die Überwachung schon entnommen. Ohne erneutes Schärfen bleibt ein stummer Transfer
        // bis zur 24-Stunden-Frist stehen. Ein Lesefehler ist keine Antwort — dieselbe Hausregel
        // wie die Erste-Byte-Frist.
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = pathWatchCoordinator(for: harness, lookup: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (rowID, synthesized) = try await runningSynthesizedTransfer(
            on: harness, coordinator: coordinator
        )
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await coordinator.networkClassChanged(.unrestricted)
        await operations.failNextLookups(1)

        await harness.deadlines.fire()

        let stillRunning = try #require(try await harness.snapshot(rowID))
        #expect(stillRunning.currentAttemptID == synthesized)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
        #expect(harness.deadlines.pendingCount >= 1)

        await harness.deadlines.fire()

        await waitUntil("Der stumme synthetisierte Versuch ist nach dem zweiten Anlauf verdrängt") {
            guard let snapshot = try? await harness.snapshot(rowID) else { return false }
            return snapshot.currentAttemptID != nil && snapshot.currentAttemptID != synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized))
    }

    @Test func aRawTransferSurvivesTheSameSwitch() async throws {
        // Die Gegenprobe, ohne die der Test oben nur zeigte, dass irgendetwas verdrängt wird: Ein
        // roh gestarteter Transfer hat dasselbe Ziel in jedem Netz und darf weiterlaufen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        await harness.coordinator.networkClassChanged(.unrestricted)

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.currentAttemptID == attemptID)
        #expect(running.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }
}

/// Dieselbe Verkabelung wie der Harness, plus die fehlbare Lesenaht. Ohne sie gäbe es den
/// vorübergehend unlesbaren Bestand im Test nicht.
private func pathWatchCoordinator(
    for harness: DownloadHarness,
    lookup: DownloadActivationRestartOperationsFake
) -> DownloadCoordinator {
    DownloadCoordinator(
        registry: harness.registry,
        fileStore: harness.fileStore,
        transport: harness.transport,
        resolver: harness.resolver,
        sources: harness.sources,
        deadlines: harness.deadlines,
        redirects: harness.redirects,
        synthesizer: harness.synthesizer,
        appPhase: { harness.appPhase.current() },
        networkClass: harness.networkSource.query,
        now: harness.clock.now,
        removalRequest: { id in try await harness.registry.requestRemoval(id: id) },
        activationAttemptLookup: { attemptID in
            try await lookup.lookup(attemptID: attemptID)
        },
        progressSink: harness.progress
    )
}

/// Der Zustand entsteht über den echten Heilweg, nicht per Hand: Eine von Hand gesetzte Marke
/// prüfte nur die halbe Zusage — nämlich die Regel, ohne den Weg, der sie überhaupt erst auslöst.
private func runningSynthesizedTransfer(
    on harness: DownloadHarness,
    coordinator: DownloadCoordinator? = nil
) async throws -> (rowID: UUID, attemptID: UUID) {
    let coordinator = coordinator ?? harness.coordinator
    // B-719 PR 1: Der Heilweg greift beim ERSTEN Start, wenn das Netz ein NAT64-Präfix anbietet —
    // kein roher Vorlauf und kein Fristablauf mehr nötig, um an den synthetisierten Zustand zu
    // kommen.
    await harness.synthesizer.setNAT64Capable(true)
    await harness.redirects.setAnswers([
        DownloadRedirectProbe(statusCode: 302, location: "http://203.0.113.7:15001/f.mkv")
    ])
    await harness.synthesizer.setResult("64:ff9b::cb00:7107")

    let row = try await harness.enqueue(allowsCellular: true)
    await coordinator.networkClassChanged(.expensive)
    await waitUntil("Der Heilversuch läuft mit übersetzter Adresse") {
        (try? await harness.snapshot(row.id))?.cellularSynthesized == true
    }
    let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
    return (row.id, attemptID)
}
