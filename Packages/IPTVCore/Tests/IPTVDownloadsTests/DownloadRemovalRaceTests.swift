import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Löschauftrag gegen alles, was ihn überholen kann (B-643, erweitert um B-642).
///
/// Auswahl und Mutation liegen in einem einzigen, nicht suspendierenden Registry-Aufruf; die Suite
/// prüft den öffentlichen Weg in beiden Reihenfolgen, reproduziert den alten zweistufigen Weg mit
/// einem Gate exakt nach dessen Read und hält die Nicht-Suspension als Compiler-Bedingung fest.
/// Dazu kommen die beiden Fenster aus B-642: die Wiedergabe-Freigabe während einer laufenden
/// Löschung und ein abgewiesener zweiter Löschaufruf.
@Suite struct DownloadRemovalRaceTests {

    enum TerminalResult: CaseIterable, Sendable {
        case completed
        case failed
        case cancelled

        var status: DownloadStatus {
            switch self {
            case .completed: .completed
            case .failed: .failed
            case .cancelled: .cancelled
            }
        }
    }

    @Test(
        "Ein Terminalereignis nach Beginn des Löschaufrufs verhindert das Löschen nicht",
        arguments: TerminalResult.allCases
    )
    func terminalEventWinningTheRemovalRaceStillDeletesTheRow(
        _ terminal: TerminalResult
    ) async throws {
        let harness = try DownloadHarness()
        let (row, attemptID) = try await downloadingRow(in: harness)
        let gate = RemovalRequestGate(registry: harness.registry)
        let coordinator = gatedCoordinator(harness: harness, gate: gate)
        let removal = Task { await coordinator.remove(id: row.id) }

        await waitUntil("Der Löschaufruf erreicht die atomare Registry-Anfrage") {
            await gate.hasEntered
        }
        #expect(await gate.hasEntered)

        let storedPath: String?
        let terminalRow: DownloadSnapshot
        do {
            storedPath = try await makeTerminal(
                terminal, rowID: row.id, attemptID: attemptID, in: harness
            )
            terminalRow = try #require(try await harness.snapshot(row.id))
        } catch {
            // Auch ein scheiternder Test darf keinen unstrukturierten Task am Gate zurücklassen.
            await gate.open()
            _ = await removal.value
            throw error
        }

        #expect(terminalRow.status == terminal.status)
        #expect(terminalRow.currentAttemptID != nil)
        if let storedPath {
            #expect(harness.fileStore.storedFileExists(relativeFilePath: storedPath))
        }

        await gate.open()
        #expect(await removal.value == .done)
        #expect(try await harness.snapshot(row.id) == nil)
        if let storedPath {
            #expect(!harness.fileStore.storedFileExists(relativeFilePath: storedPath))
        }
    }

    @Test("Gegenprobe: Ein Start überholt den Read des alten zweistufigen Löschwegs")
    func legacyReadThenWriteLosesTheRemovalRequest() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue()
        let gate = RemovalRequestGate(
            registry: harness.registry,
            strategy: .legacyReadThenWrite
        )
        let coordinator = gatedCoordinator(harness: harness, gate: gate)
        let removal = Task { await coordinator.remove(id: row.id) }

        await waitUntil("Der alte Weg hat die noch ruhende Zeile gelesen") {
            await gate.hasEntered
        }
        #expect(await gate.hasEntered)

        let started: DownloadSnapshot
        do {
            started = try #require(
                try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                    .claimedRow
            )
        } catch {
            await gate.open()
            _ = await removal.value
            throw error
        }

        #expect(started.status == .preparing)
        #expect(started.currentAttemptID != nil)

        await gate.open()
        #expect(await removal.value == .notApplicable)
        #expect(try await harness.snapshot(row.id) == started)
    }

    @Test("Ein weiterer Lösch-Tipp entfernt keine Zeile mit weiterhin gebundenem Versuch")
    func repeatedRemovalKeepsAStillActiveAttempt() async throws {
        let harness = try DownloadHarness()
        let (row, attemptID) = try await downloadingRow(in: harness)
        await harness.transport.setEmitsCancellationEvent(false)

        #expect(await harness.coordinator.remove(id: row.id) == .done)
        let removing = try #require(try await harness.snapshot(row.id))
        #expect(removing.status == .removing)
        #expect(removing.currentAttemptID == attemptID)

        #expect(await harness.coordinator.remove(id: row.id) == .notApplicable)
        let remaining = try #require(try await harness.snapshot(row.id))
        #expect(remaining.status == .removing)
        #expect(remaining.currentAttemptID == attemptID)
    }

    @Test("Ein Terminalereignis im Übergabefenster vollzieht die Löschung")
    func terminalEventBetweenPersistentIntentAndCoordinatorMarkerDeletesTheRow() async throws {
        let harness = try DownloadHarness()
        let (row, attemptID) = try await downloadingRow(in: harness)
        let gate = RemovalRequestGate(
            registry: harness.registry,
            strategy: .atomicAfterMutation
        )
        let coordinator = gatedCoordinator(harness: harness, gate: gate)
        let removal = Task { await coordinator.remove(id: row.id) }

        await waitUntil("Die Löschabsicht ist gespeichert, ihre Rückgabe aber angehalten") {
            await gate.hasEntered
        }
        #expect(try await harness.snapshot(row.id)?.status == .removing)

        let terminal = try await harness.registry.apply(
            .taskCancelled(attemptID: attemptID), to: row.id
        )
        #expect(terminal.accepted)
        #expect(terminal.snapshot == nil)

        await gate.open()
        #expect(await removal.value == .done)
        #expect(try await harness.snapshot(row.id) == nil)
    }

    /// **B-642: Solange über eine Löschung entschieden wird, gibt es keine neue Wiedergabe-Freigabe.**
    ///
    /// Ohne diesen Test war der Merker unverteidigt: Wer ihn entfernt, sah weiterhin alles grün und
    /// übergäbe dem Player eine Datei, die im selben Moment gelöscht wird. Warum `removingIDs`
    /// neben `pendingRemovals` keine Verdopplung ist, steht am Leser in
    /// `DownloadCoordinator+PlaybackLease`.
    ///
    /// **Gepinnt ist die Wirkung, nicht eine einzelne Prüfung** (zweimal
    /// nachgeschärft): `acquirePlaybackLease` prüft vor und nach dem Registry-`await`, und diesem
    /// Test genügt, dass eine der beiden steht — nachgemessen bleibt er grün, wenn nur die erste
    /// entfernt wird. Beide einzeln zu treffen hieße, den Moment zwischen zwei Suspendierungen zu
    /// takten; die Registry ist ein echter SwiftData-Aktor ohne Anhaltepunkt.
    @Test("Während der Löschentscheidung wird keine Wiedergabe mehr freigegeben")
    func noPlaybackLeaseIsHandedOutWhileARemovalIsBeingDecided() async throws {
        let harness = try DownloadHarness()
        let (row, attemptID) = try await downloadingRow(in: harness)
        _ = try await makeTerminal(.completed, rowID: row.id, attemptID: attemptID, in: harness)

        let gate = RemovalRequestGate(registry: harness.registry)
        let coordinator = gatedCoordinator(harness: harness, gate: gate)

        // Gegenprobe zuerst: Ohne laufende Löschung ist die Freigabe zu haben. Sonst bewiese die
        // Hälfte darunter nur, dass in diesem Aufbau ohnehin nie eine erteilt wird.
        guard case .acquired = await coordinator.acquirePlaybackLease(id: row.id) else {
            Issue.record("Die fertige Zeile muss vor der Löschung eine Freigabe erhalten.")
            return
        }
        await coordinator.releasePlaybackLease(id: row.id)

        let removal = Task { await coordinator.remove(id: row.id) }
        await waitUntil("Der Löschaufruf steht vor der Registry") { await gate.hasEntered }

        #expect(
            await coordinator.acquirePlaybackLease(id: row.id) == .unavailable,
            "Eine Wiedergabe wurde freigegeben, während die Löschung dieser Zeile bereits lief."
        )

        await gate.open()
        #expect(await removal.value == .done)
        #expect(try await harness.snapshot(row.id) == nil)
    }

    /// **B-642: Ein zweiter Löschaufruf läuft gar nicht erst
    /// mit.**
    ///
    /// Liefen zwei Aufrufe zur selben Zeile nebeneinander, gehörte der Merker niemandem: Wessen
    /// `defer` zuerst lief, räumte ihn weg, während der andere noch in seinem `await` stand. Danach
    /// bekäme eine Wiedergabe ihre Freigabe, und der laufende Aufruf löschte die Datei unter dem
    /// Player weg. Ein Eigentümer-Vermerk allein reichte nicht — **beide** Reihenfolgen kommen vor.
    ///
    /// Geprüft wird deshalb beides: dass der zweite Aufruf dieselbe Antwort bekommt wie zuvor und
    /// dass er die Registry **gar nicht erreicht**. Anders als die beiden Prüfungen in
    /// `acquirePlaybackLease` ist das deterministisch: Der erste Aufruf parkt am Gate.
    @Test("Ein zweiter Löschaufruf erreicht die Registry nicht und lässt den Schutz stehen")
    func aSecondRemovalNeverReachesTheRegistry() async throws {
        let harness = try DownloadHarness()
        let (row, attemptID) = try await downloadingRow(in: harness)
        _ = try await makeTerminal(.completed, rowID: row.id, attemptID: attemptID, in: harness)

        let gate = FirstRemovalOnlyGate(registry: harness.registry)
        let coordinator = gatedCoordinator(harness: harness, gate: gate)

        let first = Task { await coordinator.remove(id: row.id) }
        await waitUntil("Der erste Löschaufruf steht vor der Registry") { await gate.hasEntered }

        #expect(await coordinator.remove(id: row.id) == .notApplicable)
        #expect(
            await gate.callCount == 1,
            "Der zweite Löschaufruf ist bis zur Registry durchgelaufen."
        )
        #expect(
            await coordinator.acquirePlaybackLease(id: row.id) == .unavailable,
            "Der zweite Löschaufruf hat den Schutz des ersten mitgenommen."
        )

        await gate.open()
        #expect(await first.value == .done)
        #expect(try await harness.snapshot(row.id) == nil)
    }

    private func gatedCoordinator(
        harness: DownloadHarness,
        gate: FirstRemovalOnlyGate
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
            removalRequest: { id in try await gate.requestRemoval(id: id) }
        )
    }

    private func downloadingRow(
        in harness: DownloadHarness
    ) async throws -> (row: DownloadSnapshot, attemptID: UUID) {
        let queued = try await harness.enqueue()
        let attemptID = UUID()
        try await harness.registry.apply(.claimed(attemptID: attemptID), to: queued.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 4_000), to: queued.id
        )
        let row = try #require(try await harness.snapshot(queued.id))
        #expect(row.status == .downloading)
        return (row, attemptID)
    }

    private func gatedCoordinator(
        harness: DownloadHarness,
        gate: RemovalRequestGate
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
            removalRequest: { id in try await gate.requestRemoval(id: id) }
        )
    }

    private func makeTerminal(
        _ terminal: TerminalResult,
        rowID: UUID,
        attemptID: UUID,
        in harness: DownloadHarness
    ) async throws -> String? {
        switch terminal {
        case .completed:
            try harness.stage(attemptID, byteCount: 4_000)
            let staged = try await harness.registry.apply(
                .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: rowID
            )
            let path = try #require(staged.snapshot?.relativeFilePath)
            let byteCount = try harness.fileStore.promote(
                attemptID: attemptID, to: path, expectedByteCount: 4_000
            )
            try await harness.registry.apply(
                .stored(attemptID: attemptID, byteCount: byteCount), to: rowID
            )
            return path
        case .failed:
            try await harness.registry.apply(
                .transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: rowID
            )
            return nil
        case .cancelled:
            try await harness.registry.apply(.userRequestedCancel, to: rowID)
            try await harness.registry.apply(.taskCancelled(attemptID: attemptID), to: rowID)
            return nil
        }
    }
}

/// Hält den **ersten** Löschaufruf an und zählt mit, wie viele überhaupt ankommen (B-642).
private actor FirstRemovalOnlyGate {
    struct SecondRemovalRejected: Error {}

    private let registry: DownloadRegistry
    private let release = TestSignal()
    private(set) var callCount = 0
    private(set) var hasEntered = false

    init(registry: DownloadRegistry) {
        self.registry = registry
    }

    func requestRemoval(id: UUID) async throws -> DownloadRemovalRequestResult {
        callCount += 1
        guard callCount == 1 else { throw SecondRemovalRejected() }
        hasEntered = true
        await release.wait()
        return try await requestRemovalWithoutSuspension(from: registry, id: id)
    }

    func open() async {
        await release.open()
    }
}

/// Hält je nach Strategie den atomaren Befehl vor seinem Eintritt oder den alten zweistufigen Weg
/// nach seinem Read an. In beiden Fällen läuft `remove(id:)` zu diesem Zeitpunkt bereits.
private actor RemovalRequestGate {
    enum Strategy: Sendable {
        case atomic
        case atomicAfterMutation
        case legacyReadThenWrite
    }

    private let registry: DownloadRegistry
    private let strategy: Strategy
    private let release = TestSignal()
    private(set) var hasEntered = false

    init(registry: DownloadRegistry, strategy: Strategy = .atomic) {
        self.registry = registry
        self.strategy = strategy
    }

    func requestRemoval(id: UUID) async throws -> DownloadRemovalRequestResult {
        let legacyHadAttempt: Bool?
        switch strategy {
        case .atomic:
            legacyHadAttempt = nil
        case .atomicAfterMutation:
            let result = try await registry.requestRemoval(id: id)
            hasEntered = true
            await release.wait()
            return result
        case .legacyReadThenWrite:
            legacyHadAttempt = try await registry.download(id: id)?.status != .queued
        }
        hasEntered = true
        await release.wait()
        guard let legacyHadAttempt else {
            return try await requestRemovalWithoutSuspension(from: registry, id: id)
        }
        let result = legacyHadAttempt
            ? try await registry.apply(.userRequestedRemove, to: id)
            : try await registry.remove(id: id)
        guard result.accepted else { return .rejected(result) }
        return legacyHadAttempt ? .removalIntentStored(result) : .rowRemoved(result)
    }

    func open() async {
        await release.open()
    }
}

/// Compiler-Schranke für die eigentliche Garantie: Sobald `requestRemoval(id:)` selbst `async`
/// würde, kompiliert dieser actor-isolierte, synchrone Aufruf nicht mehr. Innerhalb dieses Aufrufs
/// kann deshalb kein Terminalereignis zwischen Auswahl und Mutation einschieben.
private func requestRemovalWithoutSuspension(
    from registry: isolated DownloadRegistry,
    id: UUID
) throws -> DownloadRemovalRequestResult {
    try registry.requestRemoval(id: id)
}
