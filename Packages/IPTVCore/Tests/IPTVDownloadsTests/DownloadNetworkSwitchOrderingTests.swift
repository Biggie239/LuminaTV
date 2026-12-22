import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Wann eine Netzmeldung etwas belegt — und wann sie nur die erste ist** (B-719).
///
/// Die Wiedereinreihung selbst steht in `DownloadNetworkSwitchRequeueTests`. Hier stehen die zwei
/// Ränder, die danach aufgefallen sind und die beide von *Reihenfolge* handeln:
///
/// - Der Nachzügler-Merker wird eingelöst, nachdem `schedulePass()` den Aktor freigegeben hat. Was
///   in diesem Fenster hereinkommt, darf die Korrektur nicht aushebeln — außer die Nutzerin selbst.
/// - Die allererste Pfadmeldung eines Prozesslaufs rotiert die Epoche, ohne dass sich für einen
///   laufenden Auftrag etwas geändert hätte. Sie ist eine Basislinie, kein Wechsel.
///
/// Wem ein Merker gehört — der dritte Rand desselben Mechanismus — steht in
/// `DownloadFailureMarkerOwnershipTests`.
struct DownloadNetworkSwitchOrderingTests {

    /// Bringt eine gescheiterte Zeile samt Merker hervor und parkt anschließend die
    /// Wechselbehandlung **im** Scheduler.
    ///
    /// Das Fenster wird damit hergestellt statt abgewartet: Das Tor vor der Auftragserzeugung hält
    /// den `schedulePass()` der Wechselbehandlung an, und der Test steht genau zwischen Beleg und
    /// Einlösung. Die zweite Zeile ohne Mobilfunk-Freigabe ist der Anlass dafür — sie wird erst
    /// durch den Wechsel ins Unbeschränkte zum Kandidaten.
    private func parkTheCorrectionInsideTheScheduler(
        _ harness: DownloadHarness, failing row: DownloadSnapshot, attempt: UUID
    ) async -> (gate: TestSignal, change: Task<Void, Never>) {
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let gate = TestSignal()
        await harness.transport.setBeginCreationGate(gate)
        let change = Task { await harness.coordinator.networkClassChanged(.unrestricted) }
        await waitUntil("Die Wechselbehandlung steht im Scheduler") {
            await harness.transport.isWaitingBeforeTaskCreation
        }
        return (gate, change)
    }

    // MARK: - Das Fenster zwischen Beleg und Einlösung

    /// **Eine zweite Meldung DERSELBEN Klasse darf die laufende Korrektur nicht wegräumen.**
    ///
    /// Die Korrektur stand hinter `schedulePass()`, und der gibt den Aktor frei. Der Pfadmonitor
    /// meldet im Leerlauf alle 13–27 s — trifft in diesem Fenster dieselbe Klasse noch einmal ein,
    /// nahm sie den Verfallszweig und löschte den Merker, den die wartende Korrektur gleich
    /// einlösen wollte. Die Zeile blieb dann dauerhaft „Fehlgeschlagen".
    @Test func dieGleichklassigeMeldungWaehrendDerKorrekturLoeschtDenBelegNicht() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        _ = try await harness.enqueue(streamID: "movie-2", allowsCellular: false)
        let parked = await parkTheCorrectionInsideTheScheduler(
            harness, failing: row, attempt: attempt
        )

        // Der Nachzügler: dieselbe Klasse ein zweites Mal, mitten in der offenen Korrektur.
        await harness.coordinator.networkClassChanged(.unrestricted)

        await parked.gate.open()
        await parked.change.value

        await waitUntil("Die Korrektur kommt trotzdem an") {
            (try? await harness.snapshot(row.id))?.status != .failed
        }
        let korrigiert = try #require(try await harness.snapshot(row.id))
        #expect(
            korrigiert.status != .failed,
            "Die gleichklassige Nachmeldung hat den bereits belegten Merker gelöscht."
        )
        #expect(korrigiert.failureReason == nil)
        // Kein Beleg bleibt liegen: Ein übriggebliebener würde bei einem späteren Wechsel eine
        // längst erledigte Zeile wiederbeleben.
        #expect(await harness.coordinator.claimedFailureRequeues.isEmpty)
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)
    }

    /// **Eine Nutzer-Absicht schlägt auch den bereits belegten Merker.**
    ///
    /// Gegen Pfadmeldungen ist der Beleg absichtlich immun — gegen die Nutzerin darf er es nicht
    /// sein. Wiederholt sie die Zeile, während die Korrektur wartet, und scheitert der Neustart
    /// **echt**, dann fände die nachlaufende Korrektur wieder ein `failed` vor und beliebte einen
    /// Fehler wieder, mit dem der Netzwechsel nichts zu tun hat. Genau das rechtfertigt die zweite
    /// Sammlung: Die Zustandsmaschine allein greift hier nicht, weil der Zustand wieder passt.
    @Test func eineNutzerWiederholungWaehrendDerKorrekturGewinnt() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        _ = try await harness.enqueue(streamID: "movie-2", allowsCellular: false)
        let parked = await parkTheCorrectionInsideTheScheduler(
            harness, failing: row, attempt: attempt
        )

        // Die Nutzerin wiederholt — und der Neustart scheitert an einem echten, eigenen Grund.
        #expect(await harness.coordinator.retry(id: row.id) == .done)
        let zweiterVersuch = UUID()
        try await harness.registry.apply(.claimed(attemptID: zweiterVersuch), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: zweiterVersuch, expectedByteCount: nil), to: row.id
        )
        try await harness.registry.apply(
            .transferFailed(attemptID: zweiterVersuch, reason: .unsupportedFormat), to: row.id
        )

        await parked.gate.open()
        await parked.change.value

        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status == .failed,
            "Die Korrektur hat einen Fehler wiederbelebt, der erst nach der Wiederholung entstand."
        )
        #expect(danach.failureReason == .unsupportedFormat)
    }

    /// **Löschen verfällt den vermerkten Merker**, obwohl der Löschweg nicht durch `apply` geht.
    ///
    /// Die sichtbare Zeile ist danach weg — das wäre auch ohne den Verfall so, weil die Korrektur
    /// auf einer unbekannten id abgewiesen wird. Deshalb prüfen die Sammlungen selbst: Ohne den
    /// Verfall überlebt der Eintrag die Absicht.
    @Test func loeschenVerfaelltDenVermerktenMerker() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .unrestricted)
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(
            await harness.coordinator.pendingFailureRequeues[row.id] != nil,
            "Ohne offenen Vermerk prüfte der Test nicht den Verfall."
        )

        #expect(await harness.coordinator.remove(id: row.id) == .done)
        #expect(
            await harness.coordinator.pendingFailureRequeues[row.id] == nil,
            "Der vermerkte Merker hat das Löschen überlebt."
        )
        #expect(
            await harness.coordinator.claimedFailureRequeues.contains(row.id) == false,
            "Ein Beleg ist nach dem Löschen liegen geblieben."
        )
    }

    /// **Löschen verfällt auch den bereits belegten Merker** — dieselbe Absicht, andere Sammlung.
    ///
    /// Der Beleg ist gegen Pfadmeldungen immun. Löschen muss ihn deshalb selbst räumen, und zwar
    /// bevor die Einlösung nach dem Wartepunkt schreibt.
    @Test func loeschenVerfaelltDenBelegtenMerker() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        _ = try await harness.enqueue(streamID: "movie-2", allowsCellular: false)
        let parked = await parkTheCorrectionInsideTheScheduler(
            harness, failing: row, attempt: attempt
        )
        #expect(
            await harness.coordinator.claimedFailureRequeues.contains(row.id),
            "Ohne offenen Beleg prüfte der Test nicht den Verfall."
        )

        #expect(await harness.coordinator.remove(id: row.id) == .done)
        #expect(
            await harness.coordinator.pendingFailureRequeues[row.id] == nil,
            "Nach dem Löschen lag noch ein Vermerk."
        )
        #expect(
            await harness.coordinator.claimedFailureRequeues.contains(row.id) == false,
            "Der belegte Merker hat das Löschen überlebt."
        )

        await parked.gate.open()
        await parked.change.value
    }

    // MARK: - Die erste Pfadmeldung ist eine Basislinie

    /// Der übernommene Transfer samt seinem Lauf — als Typ statt als Dreier-Tupel.
    private struct AdoptedTransfer {
        let row: DownloadSnapshot
        let attempt: UUID
        let run: Task<Void, Never>
    }

    /// Stellt her, was der Startabgleich nach einem Kaltstart vorfindet: eine ladende Zeile, deren
    /// Systemauftrag den Prozess überlebt hat — und **noch keine Netzlage**.
    private func adoptRunningTransfer(_ harness: DownloadHarness) async throws -> AdoptedTransfer {
        let row = try await harness.enqueue(allowsCellular: true)
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.allowsCellular: [attempt]])
        let run = Task { await harness.coordinator.run() }
        await waitUntil("Der Abgleich hat den laufenden Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }
        return AdoptedTransfer(row: row, attempt: attempt, run: run)
    }

    /// **Die erste Pfadmeldung ist kein Netzwechsel unter dem adoptierten Auftrag.**
    ///
    /// Der Startabgleich läuft, bevor der Koordinator irgendetwas über das Netz weiß; er gibt dem
    /// übernommenen Auftrag deshalb die Epoche von vor der ersten Meldung. Die Meldung „nichts →
    /// WLAN" rotiert die Epoche für B-676 — und ohne Nachstempeln sähe jeder spätere
    /// Transportfehler dieses Auftrags wie ein Netzwechsel aus: Ein Transfer mit Fortschritt finge
    /// grundlos bei null an, und ein echter Defekt würde nie als solcher angezeigt.
    @Test func dieErstePfadmeldungMachtAusDemAdoptiertenAuftragKeinenWechsel() async throws {
        let harness = try DownloadHarness()
        let adopted = try await adoptRunningTransfer(harness)
        defer { harness.transport.finish(); adopted.run.cancel() }

        // Die allererste Netzlage dieses Prozesslaufs — die Basislinie.
        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(
            .transferFailed(attemptID: adopted.attempt, reason: .networkUnavailable)
        )

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(adopted.row.id))?.status == .failed
        }
        let danach = try #require(try await harness.snapshot(adopted.row.id))
        #expect(
            danach.status == .failed,
            "Die Basislinie wurde als Netzwechsel gelesen — der Auftrag startet grundlos neu."
        )
        #expect(danach.failureReason == .networkUnavailable)
    }

    /// **Und der echte Wechsel danach zählt weiterhin** — die Gegenprobe zur Basislinie.
    ///
    /// Ein „die erste Meldung zählt für adoptierte Aufträge nie"-Merker hätte diesen Fall
    /// miterstickt: Adoption, Basislinie, dann ein wirklicher Klassenwechsel, dann der gekappte
    /// Transfer. Das Nachstempeln erhält ihn — danach ist die Basislinie die Geburts-Epoche, und
    /// der zweite Wechsel weicht von ihr ab.
    @Test func einEchterWechselNachDerBasislinieReihtDenAdoptiertenAuftragEin() async throws {
        let harness = try DownloadHarness()
        let adopted = try await adoptRunningTransfer(harness)
        defer { harness.transport.finish(); adopted.run.cancel() }

        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        harness.transport.emit(
            .transferFailed(attemptID: adopted.attempt, reason: .networkUnavailable)
        )

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(adopted.row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != adopted.attempt
        }
        let danach = try #require(try await harness.snapshot(adopted.row.id))
        #expect(danach.status != .failed, "Der echte Wechsel nach der Basislinie wurde verschluckt.")
        #expect(danach.failureReason == nil)
    }

    /// **Ein Fehler VOR der ersten Netzlage hat keinen Wechsel als Partner.**
    ///
    /// Scheitert der adoptierte Auftrag, bevor überhaupt eine Pfadmeldung eintraf, und löste die
    /// erste Meldung diesen Fehler ein, stünde derselbe Fehlbefund nur in anderer Gestalt da: eine
    /// Zeile, die ohne belegten Wechsel wieder anläuft. Inzwischen entsteht der Merker dafür gar
    /// nicht erst — die Bedingung „Netzlage bekannt" sitzt an seiner Entstehung statt am Verfall.
    @Test func einVorDerBasislinieGesetzterMerkerWirdNichtEingeloest() async throws {
        let harness = try DownloadHarness()
        let adopted = try await adoptRunningTransfer(harness)
        defer { harness.transport.finish(); adopted.run.cancel() }

        harness.transport.emit(
            .transferFailed(attemptID: adopted.attempt, reason: .networkUnavailable)
        )
        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(adopted.row.id))?.status == .failed
        }

        await harness.coordinator.networkClassChanged(.unrestricted)

        try? await Task.sleep(for: .milliseconds(200))
        #expect(
            try await harness.snapshot(adopted.row.id)?.status == .failed,
            "Die erste Netzlage hat einen Fehler korrigiert, zu dem es keinen Wechsel gab."
        )
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)
        #expect(await harness.coordinator.claimedFailureRequeues.isEmpty)
    }
}
