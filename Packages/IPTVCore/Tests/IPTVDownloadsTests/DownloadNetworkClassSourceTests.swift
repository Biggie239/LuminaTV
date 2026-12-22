import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Die Netzlage wird gelesen, nicht zugestellt** (B-719).
///
/// Der Pfadmonitor erzeugt seine Meldungen seriell, aber jede fährt in einem eigenen
/// unstrukturierten Task zum Koordinator. Ihre Ankunft ist damit ungeordnet — und der Aktor ist
/// ausgerechnet dann besetzt, wenn es darauf ankommt: Er steckt im Registry-Schreiben des
/// Transportfehlers.
///
/// Deshalb trägt der Anstoß keinen Wert mehr. Was gilt, liest der Koordinator beim Entscheiden aus
/// der Box, die der Monitor beschreibt. Diese Tests halten die drei Fälle fest, um die es dabei
/// geht: der geordnete Nachzügler, die überholte Zustellung und der Verfall, der weiterhin greifen
/// muss.
struct DownloadNetworkClassSourceTests {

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
        return row
    }

    // MARK: - Ein Wechsel hin und zurück ist zwei Wechsel

    /// **Ein zusammengefallener Wechsel hin und zurück rotiert trotz gleicher Endklasse.**
    ///
    /// Wechselt das Netz schnell von A nach B und zurück nach A, bevor der Koordinator liest, sieht
    /// er nur den Endwert — und der ist derselbe wie vorher. Der Vergleich zweier Momentaufnahmen
    /// sähe hier keinen Wechsel, obwohl zwei stattgefunden haben und der laufende Transfer genau am
    /// ersten gestorben sein kann.
    ///
    /// Das ist der Preis des Lesens statt Zustellens — vorher fuhr jeder Wert einzeln
    /// mit und rotierte. Beobachtete Information darf dabei nicht verlorengehen: Die Quelle zählt
    /// deshalb die überschrittenen Grenzen mit, und danach fragt der Koordinator.
    @Test func einKoaleszierterBlipRotiertTrotzGleicherKlasse() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await failedRowWithMarker(harness, on: .expensive)

        // Hin und zurück, beides ohne Anstoß — genau das Zusammenfallen, um das es geht.
        harness.networkSource.record(.unrestricted)
        harness.networkSource.record(.expensive)
        await harness.coordinator.refreshNetworkClass()

        await waitUntil("Die Korrektur kommt an") {
            (try? await harness.snapshot(row.id))?.status != .failed
        }
        let korrigiert = try #require(try await harness.snapshot(row.id))
        #expect(
            korrigiert.status != .failed,
            "Der zusammengefallene Wechsel wurde übersehen — die Zeile scheitert endgültig."
        )
        #expect(korrigiert.failureReason == nil)
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)
        #expect(await harness.coordinator.claimedFailureRequeues.isEmpty)
    }

    /// **Eine wiederholte gleiche Klasse ohne Grenzübertritt lässt den Merker weiter verfallen.**
    ///
    /// Die Gegenprobe zum Test darüber und zugleich die Zusicherung: Ein gewöhnlicher
    /// Fehler wartet nicht auf den nächsten Netzwechsel. Meldet die Quelle eine neue Beobachtung
    /// **ohne** Grenzübertritt, gab es zu diesem Fehler keinen Partner.
    @Test func eineWiederholteGleicheKlasseOhneGrenzeVerfaelltWeiter() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await failedRowWithMarker(harness, on: .unrestricted)

        harness.networkSource.record(.unrestricted)
        await harness.coordinator.refreshNetworkClass()

        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)
        #expect(await harness.coordinator.claimedFailureRequeues.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Eine gleichklassige Beobachtung hat eine gescheiterte Zeile wiederbelebt."
        )
    }

    // MARK: - Gelesen wird beim Entscheiden, nicht beim Zustellen

    /// **Der geordnete Nachzügler löscht den Beleg nicht.**
    ///
    /// Der gefährliche Fall ist nicht die überholte Zustellung, sondern die geordnete: Der Monitor
    /// erzeugt kurz vor dem Wechsel noch eine Meldung derselben Klasse — an Übergängen kommen sie
    /// gebündelt —, und deren Task erreicht den Koordinator erst nach dem Transportfehler. Fuhr der
    /// Wert mit, widerlegte diese veraltete Aussage den Merker, und die Zeile blieb dauerhaft
    /// „Fehlgeschlagen".
    ///
    /// Jetzt trägt der Anstoß keinen Wert mehr: Der Nachzügler liest beim Entscheiden die Quelle
    /// und findet dort längst den Wechsel — er belegt den Merker, statt ihn zu löschen.
    @Test func derGeordneteGleichklassigeNachzueglerLoeschtDenBelegNicht() async throws {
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
        let attempt = try #require(attemptID)

        // Der Monitor erzeugt zuerst dieselbe Klasse noch einmal — der zugehörige Anstoß bleibt
        // aber unterwegs, während der Transportfehler eintrifft.
        harness.networkSource.record(.expensive)
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        // Und erst danach erzeugt der Monitor den echten Wechsel. Jetzt kommt der liegengebliebene
        // Anstoß an — er liest die Gegenwart, nicht seinen Erzeugungsstand.
        harness.networkSource.record(.unrestricted)
        await harness.coordinator.refreshNetworkClass()

        await waitUntil("Die Korrektur kommt an") {
            (try? await harness.snapshot(row.id))?.status != .failed
        }
        let korrigiert = try #require(try await harness.snapshot(row.id))
        #expect(
            korrigiert.status != .failed,
            "Der veraltete gleichklassige Anstoß hat den Merker widerlegt."
        )
        #expect(korrigiert.failureReason == nil)
    }

    /// **Eine überholte Zustellung dreht den Pegel nicht zurück.**
    ///
    /// Zwei Anstöße auf derselben Beobachtung sind kein zweiter Vorgang: Der erste nimmt sie an,
    /// der zweite prallt an der Nummer ab. Ohne diese Prüfung sähe der zweite eine „Änderung"
    /// gegenüber sich selbst nicht — aber ein Anstoß, der eine ÄLTERE Beobachtung trüge, würde die
    /// Epoche zurückrotieren und für 13–27 Sekunden die falsche Netzklasse anzeigen.
    @Test func eineUeberholteZustellungWirdVerworfen() async throws {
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
        let attempt = try #require(attemptID)
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        // Ein zweiter Anstoß ohne neue Beobachtung: derselbe Vorgang, kein neuer.
        await harness.coordinator.refreshNetworkClass()

        #expect(
            await harness.coordinator.pendingFailureRequeues.isEmpty == false,
            "Ein Anstoß ohne neue Beobachtung hat den Merker widerlegt."
        )
        #expect(await harness.coordinator.currentNetworkClass == .expensive)
    }

    /// **Der Verfall greift weiter — bei einer aktuellen gleichklassigen Lesung.**
    ///
    /// Die Zusicherung darf nicht verlorengehen: Ein gewöhnlicher Fehler wartet nicht
    /// auf den nächsten Netzwechsel. Meldet die Quelle beim Lesen wirklich noch dieselbe Klasse,
    /// gab es zu diesem Fehler keinen Partner, und der Merker verfällt wie bisher.
    @Test func derVerfallGreiftBeiAktuellerGleichklassigerLesung() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.unrestricted)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .timedOut)
        )
        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        // Die Quelle meldet beim Lesen dieselbe Klasse — kein Partner für diesen Fehler.
        await harness.observeNetworkClass(.unrestricted)
        #expect(await harness.coordinator.pendingFailureRequeues.isEmpty)

        // Ein späterer, unbeteiligter Wechsel darf die Zeile deshalb nicht wiederbeleben.
        await harness.observeNetworkClass(.expensive)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Ein späterer, unbeteiligter Netzwechsel hat eine gescheiterte Zeile neu gestartet."
        )
    }
}
