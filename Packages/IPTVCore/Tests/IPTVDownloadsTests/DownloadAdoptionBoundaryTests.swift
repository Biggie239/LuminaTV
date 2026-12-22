import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Wann ein beim Start übernommener Download als „geboren" gilt** (B-719).
///
/// Drei Korrekturen haben diese eine Zuweisung nachgeschärft: erst die Basislinie (die erste
/// Netzlage ist kein Wechsel), dann ihre Begrenzung auf genau eine Grenze, zuletzt das Fenster
/// davor — der Pfadmonitor läuft schon, während der Startabgleich noch arbeitet.
///
/// Die gemeinsame Wurzel war, dass der Geburtsstand aus einem beweglichen Wert zu einem
/// rennabhängigen Zeitpunkt gelesen wurde. Jetzt ist er eine Konstante des Laufs: Ein adoptierter
/// Auftrag ist älter als alles, was dieser Koordinator je beobachtet hat. Damit geht kein Zeitpunkt
/// mehr ein — und diese Tests halten beide Richtungen fest.
struct DownloadAdoptionBoundaryTests {

    /// Legt eine ladende Zeile an, deren Systemauftrag den Prozess überlebt hat — **ohne** den Lauf
    /// schon zu starten. Damit lässt sich alles herstellen, was vor der Adoption passiert.
    private func pendingAdoption(
        _ harness: DownloadHarness
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(allowsCellular: true)
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.allowsCellular: [attempt]])
        return (row, attempt)
    }

    /// **Ein Wechsel während des Startabgleichs bleibt dem adoptierten Auftrag erhalten.**
    ///
    /// Der Pfadmonitor läuft, bevor der Lauf beginnt, und der Abgleich hat viele Wartepunkte. Beide
    /// Beobachtungen — Basislinie und echter Wechsel — können also verarbeitet sein, während es den
    /// laufenden Versuch für den Koordinator noch gar nicht gibt. Das Nachstempeln lief dann ins
    /// Leere, und die Adoption schrieb dem Auftrag den Stand von **nach** dem Wechsel zu: Sein
    /// gepufferter Transportfehler landete endgültig im Fehler statt in der Warteschlange.
    ///
    /// Der Anfangsstand des Laufs hängt an keinem Zeitpunkt — deshalb ist dieser Test zugleich der
    /// Abschluss einer Reihe, in der dieselbe Zuweisung dreimal nachgeschärft wurde.
    @Test func derWechselWaehrendDesAbgleichsBleibtDemAdoptiertenAuftragErhalten() async throws {
        let harness = try DownloadHarness()
        let (row, attempt) = try await pendingAdoption(harness)

        // Beides vor dem Lauf: die erste Netzlage und ein echter Wechsel.
        await harness.observeNetworkClass(.expensive)
        await harness.observeNetworkClass(.unrestricted)

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await waitUntil("Der Abgleich hat den laufenden Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attempt
        }
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status != .failed,
            "Der Wechsel vor der Adoption wurde gelöscht — die Zeile scheitert endgültig."
        )
        #expect(danach.failureReason == nil)
    }

    /// **Die Basislinie allein ist weiterhin kein Wechsel** — die Gegenprobe.
    ///
    /// Ohne sie wäre nicht belegt, dass der Anfangsstand nicht zu früh liegt: Die erste Netzlage
    /// überhaupt darf auch dann keine Wiedereinreihung auslösen, wenn sie vor der Adoption
    /// verarbeitet wurde.
    @Test func nurDieBasislinieVorDemAbgleichMachtKeinenWechsel() async throws {
        let harness = try DownloadHarness()
        let (row, attempt) = try await pendingAdoption(harness)

        await harness.observeNetworkClass(.unrestricted)

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await waitUntil("Der Abgleich hat den laufenden Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(try await harness.snapshot(row.id)?.failureReason == .networkUnavailable)
    }

    /// **Die Historie eines Pipeline-Neuaufbaus gilt als bereits verarbeitet.**
    ///
    /// Die Box gehört dem Prozess und überlebt den Neuaufbau; nur der Koordinator entsteht neu.
    /// Ohne Gegenmaßnahme sähe er die **gesamte** Prozesshistorie als „seit meinem letzten Blick"
    /// und erklärte jeden übernommenen Auftrag zum Opfer längst verarbeiteter Wechsel. Er liest
    /// deshalb beim Aufbau einmal die Quelle und übernimmt ihren Stand als Startstand.
    ///
    /// Was danach kommt, zählt wieder regulär — das prüft der Test darunter.
    @Test func dieHistorieEinesNeuaufbausGiltAlsBereitsVerarbeitet() async throws {
        let vorlauf = try DownloadHarness()
        vorlauf.networkSource.record(.unrestricted)
        vorlauf.networkSource.record(.expensive)
        vorlauf.networkSource.record(.unrestricted)

        // Der Neuaufbau im selben Prozess: dieselbe Box, ein frischer Koordinator.
        let harness = try DownloadHarness(reusing: vorlauf)
        let row = try await harness.enqueue(allowsCellular: true)
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.allowsCellular: [attempt]])
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await waitUntil("Der Abgleich hat den laufenden Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }

        await harness.coordinator.refreshNetworkClass()
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status == .failed,
            "Die geerbte Historie wurde als Wechsel unter diesem Auftrag gelesen."
        )
        #expect(danach.failureReason == .networkUnavailable)
    }

    /// **Zwei vor der ersten Lesung aufgezeichnete Grenzen sind Basislinie UND Wechsel**.
    ///
    /// Adoptiert der Startabgleich einen Hintergrund-Auftrag, und zeichnet der Monitor danach
    /// sowohl die Anfangsklasse als auch einen echten Wechsel auf, bevor der Koordinator zum ersten
    /// Mal liest, fällt beides zu einer Lesung zusammen. Nur die **erste** Grenze ist die
    /// Basislinie; die zweite lief nachweislich unter dem übernommenen Auftrag und darf nicht mit
    /// nachgestempelt werden — sonst endet ein Transfer, den genau dieser Wechsel gekappt hat, als
    /// endgültiger Fehler.
    @Test func zweiVorDerErstenLesungAufgezeichneteGrenzenSindBasislinieUndWechsel() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.allowsCellular: [attempt]])
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await waitUntil("Der Abgleich hat den laufenden Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }

        // Anfangsklasse und echter Wechsel, beide vor der ersten Lesung.
        harness.networkSource.record(.expensive)
        harness.networkSource.record(.unrestricted)
        await harness.coordinator.refreshNetworkClass()
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attempt
        }
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status != .failed,
            "Der mit der Basislinie zusammengefallene Wechsel wurde gelöscht."
        )
        #expect(danach.failureReason == nil)
    }

    /// **Ein zweiter Lauf auf demselben Koordinator darf den Geburtsstand nicht zurücksetzen.**
    ///
    /// `DownloadService` startet denselben Koordinator nach einem erschöpften Schreibpfad erneut.
    /// Der Abgleich hat bisher jeden übernommenen Auftrag mit dem Anfangsstand des *Prozesses*
    /// gestempelt. Ein Versuch, der erst nach späteren Wechseln begann, galt danach als Opfer
    /// der gesamten Historie: Sein nächster ganz gewöhnlicher Timeout wurde zum Netzwechsel.
    @Test func derZweiteLaufBehaeltDenGeburtsstandDesLaufendenVersuchs() async throws {
        let harness = try DownloadHarness()
        let ersterLauf = Task { await harness.coordinator.run() }

        await harness.observeNetworkClass(.expensive)
        await harness.observeNetworkClass(.unrestricted)
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet nach den Wechseln") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        let attempt = try #require(attemptID)
        let geburt = try #require(await harness.coordinator.activeAttempt?.bornAtBoundaries)

        harness.transport.finish()
        await ersterLauf.value
        harness.transport.rotateEventStream()
        await harness.transport.setAlive([.allowsCellular: [attempt]])

        let zweiterLauf = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); zweiterLauf.cancel() }
        await waitUntil("Der zweite Lauf hat denselben Auftrag übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }
        #expect(
            await harness.coordinator.activeAttempt?.bornAtBoundaries == geburt,
            "Der zweite Lauf hat den Geburtsstand auf den Prozessanfang zurückgesetzt."
        )

        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(try await harness.snapshot(row.id)?.failureReason == .networkUnavailable)
    }
}
