import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Schutz hängt an der Verbindungsgrenze des Kontos (B-859, Teil 1): Sperre je Konto, Wache und
/// Abbruch-Erkennung nur bei Grenze 1, Fortsetzbarkeit aus den Antwort-Kopfzeilen.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `twinsOfOneAccountBlockEachOther`
/// 2. `aHoldForAnotherAccountLeavesTheRowRunning`
/// 3. `multipleAndUnknownLimitsMakeTheHoldANoOp` (2 Argumente)
/// 4. `theWatchArmsOnlyOnASingleConnectionAccount` (3 Argumente)
/// 5. `aProviderCutKeepsTheOldPathWithoutASingleLimit` (2 Argumente)
/// 6. `aProviderCutStillSuspendsOnASingleLimit`
/// 7. `theAssessmentReportsPercentAndResumability`
/// 8. `theAssessmentWithoutHintsCountsAsNotResumable`
/// 9. `theAssessmentSeesNothingForOtherLimits`
/// 10. `theAssessmentSeesAnExistingHoldInsteadOfATransfer`
/// 11. `resumeHintsAllowResumingOnlyWithFingerprintAndRanges`
/// 12. `theContentionPolicyAppliesOnlyToASingleLimit`
/// 13. `aLimitThatTurnsSingleReachesTheRunningTwinTransfer`
/// 14. `aLimitThatTurnsMultipleReleasesTheTwinFromTheHold`
/// 15. `aTwinClaimedBeforeTheHoldParksAndResumes`
@Suite struct DownloadConnectionLimitTests {

    private struct Running {
        let harness: DownloadHarness
        let task: Task<Void, Never>
        let row: DownloadSnapshot
        let attempt: UUID
        let sourceID: UUID
    }

    private func running(
        limit: ConnectionLimit?, contentionWatch: Bool = false, expected: Int64 = 10_000
    ) async throws -> Running {
        let harness = try DownloadHarness(contentionWatch: contentionWatch)
        let task = Task { await harness.coordinator.run() }
        let sourceID = UUID()
        if let limit { await harness.limits.set(limit, for: sourceID) }
        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        await waitUntil("Zeile läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attempt = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: 2_500, expectedByteCount: expected)
        )
        await waitUntil("Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 2_500
        }
        return Running(harness: harness, task: task, row: row, attempt: attempt, sourceID: sourceID)
    }

    // MARK: Sperre je Konto

    @Test func twinsOfOneAccountBlockEachOther() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let playlist = UUID()
        let xtream = UUID()
        await harness.limits.set(.single(account: "konto"), for: playlist)
        await harness.limits.set(.single(account: "konto"), for: xtream)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.awaitStartupPass()

        // Die Playlist-Fassung spielt: Die Xtream-Fassung desselben Kontos darf nicht anlaufen.
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: playlist))
        let twinRow = try await harness.enqueue(streamID: "twin", sourceID: xtream)
        await harness.coordinator.schedulePass()
        // Ohne gleichzeitigen Startdurchlauf (`awaitStartupPass`) lässt schon der Claim die Zeile aus. Den Weg, auf
        // dem ein Durchlauf sie mit veraltetem Stand beansprucht, prüft `aTwinClaimedBeforeTheHoldParksAndResumes`.
        #expect(try await harness.snapshot(twinRow.id)?.status == .queued)
        #expect(await harness.transport.begunAttempts.isEmpty)

        await harness.coordinator.endPlaybackHold(sourceID: playlist)
        await waitUntil("Die Zwillings-Zeile läuft nach dem Ende der Sperre") {
            (try? await harness.snapshot(twinRow.id))?.status == .downloading
        }
    }

    /// Der Durchlauf hat die Zwillings-Zeile beansprucht, bevor die Wiedergabe der Playlist-Fassung das Konto
    /// sperrte (B-983: in der CI geschah das durch Zufall). Die letzte Prüfung vor `begin` parkt sie seit B-967 in
    /// `suspended(.ownPlayback)`, es entsteht kein Auftrag, und nach der Sperre läuft sie von selbst an.
    @Test func aTwinClaimedBeforeTheHoldParksAndResumes() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let playlist = UUID()
        let xtream = UUID()
        await harness.limits.set(.single(account: "konto"), for: playlist)
        await harness.limits.set(.single(account: "konto"), for: xtream)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.awaitStartupPass()
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let twinRow = try await harness.enqueue(streamID: "twin", sourceID: xtream)
        let pass = Task { await harness.coordinator.schedulePass() }
        await waitUntil("Der Start hängt in der Auflösung") { await harness.resolver.callCount == 1 }

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: playlist))
        await gate.open()
        await pass.value

        let parked = try #require(try await harness.snapshot(twinRow.id))
        #expect(parked.status == .suspended)
        #expect(parked.suspensionReason == .ownPlayback)
        #expect(await harness.transport.begunAttempts.isEmpty)

        await harness.coordinator.endPlaybackHold(sourceID: playlist)
        await waitUntil("Die Zwillings-Zeile läuft nach dem Ende der Sperre") {
            (try? await harness.snapshot(twinRow.id))?.status == .downloading
        }
    }

    @Test func aHoldForAnotherAccountLeavesTheRowRunning() async throws {
        let fixture = try await running(limit: .single(account: "eins"))
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let other = UUID()
        await harness.limits.set(.single(account: "zwei"), for: other)

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: other))

        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        await harness.coordinator.endPlaybackHold(sourceID: other)
    }

    @Test(arguments: [ConnectionLimit.multiple, ConnectionLimit.unknown])
    func multipleAndUnknownLimitsMakeTheHoldANoOp(limit: ConnectionLimit) async throws {
        let fixture = try await running(limit: limit)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        let granted = await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)

        #expect(granted, "Ein No-op meldet Erfolg.")
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(await harness.coordinator.playbackHolds.isEmpty, "Es wird nichts gezählt.")

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty, "Und nichts bleibt zurück.")
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
    }

    // MARK: Wache und Abbruch-Erkennung

    @Test(arguments: [
        (ConnectionLimit.single(account: "a"), 1),
        (ConnectionLimit.multiple, 0),
        (ConnectionLimit.unknown, 0)
    ])
    func theWatchArmsOnlyOnASingleConnectionAccount(limit: ConnectionLimit, watches: Int) async throws {
        let fixture = try await running(limit: limit, contentionWatch: true)
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }

        #expect(await fixture.harness.coordinator.contentionWatches.count == watches)
    }

    @Test(arguments: [ConnectionLimit.multiple, ConnectionLimit.unknown])
    func aProviderCutKeepsTheOldPathWithoutASingleLimit(limit: ConnectionLimit) async throws {
        let fixture = try await running(limit: limit)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        harness.transport.emit(.transferContended(
            attemptID: fixture.attempt, resumable: true, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(fixture.row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != fixture.attempt
        }

        let after = try #require(try await harness.snapshot(fixture.row.id))
        #expect(after.status != .suspended, "Kein „Zugang anderswo genutzt“ ohne Grenze 1.")
        #expect(after.suspensionReason == nil)
        #expect(await harness.transport.discardedResumeData.contains(fixture.attempt))
    }

    @Test func aProviderCutStillSuspendsOnASingleLimit() async throws {
        let fixture = try await running(limit: .single(account: "a"))
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        harness.transport.emit(.transferContended(
            attemptID: fixture.attempt, resumable: true, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        #expect(try await harness.snapshot(fixture.row.id)?.suspensionReason == .accessContended)
    }

    // MARK: Auskunft für den Dialog

    @Test func theAssessmentReportsPercentAndResumability() async throws {
        let fixture = try await running(limit: .single(account: "a"))
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumeHints(
            DownloadResumeHints(supportsPartialRequests: true, hasEntityTag: true, hasLastModified: false),
            for: fixture.attempt
        )

        let assessment = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)

        #expect(assessment.limit == .single(account: "a"))
        #expect(assessment.ownHoldCount == 0)
        #expect(assessment.transfer == .init(percent: 25, resumable: true))
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading, "Sie pausiert nichts.")
    }

    @Test func theAssessmentWithoutHintsCountsAsNotResumable() async throws {
        let fixture = try await running(limit: .single(account: "a"))
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }

        let assessment = await fixture.harness.coordinator.playbackStartAssessment(
            sourceID: fixture.sourceID
        )

        #expect(assessment.transfer == .init(percent: 25, resumable: false))
    }

    @Test func theAssessmentSeesNothingForOtherLimits() async throws {
        let fixture = try await running(limit: .multiple)
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }

        let assessment = await fixture.harness.coordinator.playbackStartAssessment(
            sourceID: fixture.sourceID
        )

        #expect(assessment.limit == .multiple)
        #expect(assessment.transfer == nil)
    }

    @Test func theAssessmentSeesAnExistingHoldInsteadOfATransfer() async throws {
        let fixture = try await running(limit: .single(account: "a"))
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)

        let assessment = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)

        #expect(assessment.ownHoldCount == 1)
        #expect(assessment.transfer == nil)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    // MARK: Reine Regeln

    @Test func resumeHintsAllowResumingOnlyWithFingerprintAndRanges() {
        func hints(_ ranges: Bool, _ tag: Bool, _ modified: Bool) -> DownloadResumeHints {
            DownloadResumeHints(
                supportsPartialRequests: ranges, hasEntityTag: tag, hasLastModified: modified
            )
        }
        #expect(hints(true, true, false).allowsResuming)
        #expect(hints(true, false, true).allowsResuming)
        #expect(hints(true, false, false).allowsResuming == false)
        #expect(hints(false, true, true).allowsResuming == false)
        // Testanbieter A: weder Prüfwert noch `Accept-Ranges: bytes`.
        #expect(hints(false, false, false).allowsResuming == false)
    }

    @Test func theContentionPolicyAppliesOnlyToASingleLimit() {
        #expect(DownloadPolicy.contentionApplies(to: .single(account: "a")))
        #expect(DownloadPolicy.contentionApplies(to: .multiple) == false)
        #expect(DownloadPolicy.contentionApplies(to: .unknown) == false)
    }

    // MARK: Konto-Antwort gilt für alle Quellen

    @Test func aLimitThatTurnsSingleReachesTheRunningTwinTransfer() async throws {
        // Zwei Quellen eines Kontos, beide bisher „mehrere“; auf der Xtream-Fassung läuft ein Download.
        let fixture = try await running(limit: .multiple)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let playlist = UUID()
        await harness.limits.set(.multiple, for: playlist)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: playlist))
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        await harness.coordinator.endPlaybackHold(sourceID: playlist)

        // Der Anbieter meldet jetzt 1; die Auffrischung betraf nur die Playlist-Quelle, das Konto
        // gilt aber für beide.
        await harness.limits.set(.single(account: "konto"), for: playlist)
        await harness.limits.set(.single(account: "konto"), for: fixture.sourceID)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: playlist))

        await waitUntil("Der Zwilling wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        #expect(try await harness.snapshot(fixture.row.id)?.suspensionReason == .ownPlayback)
        let held = await harness.coordinator.playbackHeldSourceIDs()
        #expect(held.contains(fixture.sourceID), "Der Claim lässt auch den Zwilling aus.")
        await harness.coordinator.endPlaybackHold(sourceID: playlist)
    }

    @Test func aLimitThatTurnsMultipleReleasesTheTwinFromTheHold() async throws {
        let fixture = try await running(limit: .single(account: "konto"))
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let playlist = UUID()
        await harness.limits.set(.single(account: "konto"), for: playlist)

        // Der Anbieter wechselt auf „mehrere“, bevor die Playlist-Quelle startet.
        await harness.limits.set(.multiple, for: playlist)
        await harness.limits.set(.multiple, for: fixture.sourceID)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: playlist))

        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(await harness.coordinator.playbackHeldSourceIDs().isEmpty)
        await harness.coordinator.endPlaybackHold(sourceID: playlist)
    }
}
