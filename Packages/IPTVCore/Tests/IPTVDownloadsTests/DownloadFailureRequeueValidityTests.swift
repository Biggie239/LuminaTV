import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Wie lange die Behauptung „zu diesem Fehler gehört ein Netzwechsel" gilt** (B-719).
///
/// Der Nachzügler-Merker verfiel bisher nur, wenn der Pfadmonitor zwischendurch überhaupt etwas
/// meldete. Das sichert er nicht zu — bleibt er stumm und meldet als Nächstes einen echten Wechsel,
/// startete ein längst gescheiterter Download unvermittelt neu, im Zweifel über Mobilfunk.
///
/// Zwei Antworten darauf, und beide stehen hier: Ist der Wechsel beim Fehler bereits aufgezeichnet,
/// wird sofort richtig eingeordnet und es entsteht gar kein Merker. Und ein Merker, den niemand
/// beantwortet, verfällt nach einer Haltbarkeit. Erkannt wird weiterhin exakt über die Epoche; die
/// Frist begrenzt nur die Gültigkeit einer unbeantworteten Behauptung.
struct DownloadFailureRequeueValidityTests {

    /// Bringt eine Zeile auf der angegebenen Netzlage zum Laufen und lässt sie dann scheitern —
    /// der Ausgangspunkt für jede Frage nach dem Nachzügler-Merker.
    private func failedRowWithMarker(
        _ harness: DownloadHarness, on networkClass: DownloadNetworkClass
    ) async throws -> DownloadSnapshot {
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(networkClass)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .networkUnavailable)
        )
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        // Dieselbe Lücke wie in `einGewoehnlicherFehlerUeberlebtDieNaechstePfadmeldungNicht`
        // (B-887): `failed` steht vor dem Merker. Ohne diese Wartestelle könnte die nächste
        // Netzmeldung des Tests vor ihm ankommen.
        await waitUntil("Der Merker steht") {
            await harness.coordinator.pendingFailureRequeues[row.id] != nil
        }
        return row
    }

    /// Startet eine Zeile, **nachdem** die Quelle bereits eine Grenze aufgezeichnet hat, und lässt
    /// sie scheitern. Der Wechsel liegt damit nachweislich VOR dem Beginn dieses Versuchs.
    ///
    /// **Die Zeile entsteht erst nach der Aufzeichnung** (B-887). Vorher stand sie schon vor der
    /// ersten Netzmeldung in der Warteschlange. Hatte `run()` seinen Startabgleich bis dahin
    /// abgeschlossen, startete der Durchlauf INNERHALB dieser Meldung den Download — vor der
    /// Aufzeichnung, mit dem alten Grenzstand. Sein Scheitern war dann zu Recht ein Netzwechsel,
    /// und der Test fiel rot (1 von 300 Wiederholungen unter Last; im Protokoll belegt: Abgleich
    /// vor der Netzmeldung, Start direkt danach). Welcher Durchlauf die Zeile jetzt auch greift,
    /// er sieht die Grenze schon.
    private func rowStartedAfterAnUnreadBoundary(
        _ harness: DownloadHarness, refreshBeforeFailure: Bool
    ) async throws -> DownloadSnapshot {
        await harness.observeNetworkClass(.unrestricted)
        // Die Grenze wird aufgezeichnet, aber nicht gelesen — der Anstoß bleibt unterwegs.
        harness.networkSource.record(.expensive)
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Der Versuch startet nach der Aufzeichnung") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        if refreshBeforeFailure { await harness.coordinator.refreshNetworkClass() }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .networkUnavailable)
        )
        await waitUntil("Der Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.currentAttemptID != attemptID || snapshot.status != .downloading
        }
        return row
    }

    /// **Eine vor dem Start aufgezeichnete Grenze zählt nicht — unverarbeitet.**
    ///
    /// Der Blick in die Quelle fragte bisher nur, ob sie dem Koordinator voraus ist. Startet der
    /// Scheduler in diesem Fenster einen neuen Transfer, begann der aber **nach** dem Wechsel und
    /// hat mit ihm nichts zu tun. Sein Scheitern wurde trotzdem als Netzwechsel gelesen: Die Zeile
    /// wurde wiedereingereiht und ihr Fortschritt verworfen.
    @Test func eineVorDemStartAufgezeichneteGrenzeZaehltNichtUnverarbeitet() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await rowStartedAfterAnUnreadBoundary(harness, refreshBeforeFailure: false)
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Eine Grenze von vor dem Start wurde diesem Versuch zugeschrieben."
        )

        // Und auch die nachlaufende Verarbeitung darf ihn nicht nachträglich wiederbeleben.
        await harness.coordinator.refreshNetworkClass()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(try await harness.snapshot(row.id)?.status == .failed)
    }

    /// **Und ebenso wenig, wenn sie zwischen Start und Fehler verarbeitet wird.**
    ///
    /// Dieselbe Grenze, nur ein anderer Zustellzeitpunkt: Sie ist beim Scheitern bereits verarbeitet
    /// und hat die Epoche rotiert. Der frühere Epochenvergleich sah darin einen Wechsel unter dem
    /// Versuch — obwohl der erst danach begann. Genau diese zweite Hälfte bleibt offen, wenn man nur
    /// den Blick in die Quelle versuchsbezogen macht und den Epochenvergleich stehen lässt.
    @Test func eineVorDemStartAufgezeichneteGrenzeZaehltNichtVerarbeitet() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await rowStartedAfterAnUnreadBoundary(harness, refreshBeforeFailure: true)
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Die inzwischen verarbeitete Alt-Grenze wurde diesem Versuch zugeschrieben."
        )
        #expect(try await harness.snapshot(row.id)?.failureReason == .networkUnavailable)
    }

    /// **Ein bereits aufgezeichneter Wechsel wird beim Fehler sofort eingeordnet.**
    ///
    /// Steht der Wechsel schon in der Quelle, ist er nachweislich erzeugt — dann braucht es weder
    /// einen Merker noch eine spätere Korrektur. Der Blick in die Quelle nimmt dem Nachzügler-Weg
    /// den halben Anwendungsfall und macht die Einordnung sofort richtig.
    @Test func einBereitsAufgezeichneterWechselWirdBeimFehlerSofortEingeordnet() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.expensive)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }

        // Der Wechsel ist aufgezeichnet, aber noch nicht gelesen — genau der 336-ms-Fall vom Gerät,
        // nur andersherum: Diesmal überholt die Aufzeichnung den Fehler.
        harness.networkSource.record(.unrestricted)
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .networkUnavailable)
        )

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading
        }
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(danach.status != .failed, "Der bereits aufgezeichnete Wechsel wurde übersehen.")
        #expect(
            await harness.coordinator.pendingFailureRequeues.isEmpty,
            "Für eine sofort richtige Einordnung darf kein Merker entstehen."
        )
    }

    /// **Ein später, unbeteiligter Wechsel belebt einen alten Fehler nicht.**
    ///
    /// Der Merker behauptet „zu diesem Fehler ist eine Wechselmeldung unterwegs". Bisher verfiel er
    /// nur, wenn zwischendurch überhaupt eine gleichklassige Beobachtung eintraf — und das sichert
    /// der Pfadmonitor nicht zu. Bleibt er stumm und meldet als Nächstes einen echten Wechsel,
    /// startete der längst gescheiterte Download unvermittelt neu, im Zweifel über Mobilfunk.
    ///
    /// Die Behauptung hat deshalb eine Haltbarkeit. Sie erkennt nichts — erkannt wird weiterhin über
    /// die Epoche —, sie begrenzt nur, wie lange eine unbeantwortete Behauptung offen bleibt.
    @Test func einSpaeterUnbeteiligterWechselBelebtDenFehlerNicht() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await failedRowWithMarker(harness, on: .unrestricted)
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty == false)

        // Der Monitor schweigt — und meldet erst weit jenseits der Haltbarkeit einen echten Wechsel.
        harness.clock.advance(by: .seconds(31))
        await harness.observeNetworkClass(.expensive)

        try? await Task.sleep(for: .milliseconds(200))
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Ein Wechsel lange nach dem Fehler hat die Zeile unvermittelt neu gestartet."
        )
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)
        #expect(await harness.coordinator.claimedFailureRequeues.isEmpty)
    }

    /// **Und innerhalb der Haltbarkeit reiht derselbe Wechsel weiterhin ein** — die Gegenprobe.
    ///
    /// Ohne sie wäre nicht belegt, dass die Frist den Kernfall unangetastet lässt: Am Gerät lagen
    /// zwischen Pfadwechsel und Fehlermeldung 336 Millisekunden.
    @Test func einWechselKurzNachDemFehlerReihtWeiterEin() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await failedRowWithMarker(harness, on: .unrestricted)

        harness.clock.advance(by: .milliseconds(336))
        await harness.observeNetworkClass(.expensive)

        await waitUntil("Die Korrektur kommt an") {
            (try? await harness.snapshot(row.id))?.status != .failed
        }
        #expect(try await harness.snapshot(row.id)?.status != .failed)
    }
}
