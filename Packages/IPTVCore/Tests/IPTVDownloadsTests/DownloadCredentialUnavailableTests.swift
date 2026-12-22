import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Ein nicht lesbarer Schlüsselbund tötet keinen Download mehr** (B-746, PR 1).
///
/// **Der gemessene Anlass** (iPhone, 2026-08-28, Kabel und `idevicesyslog`): Zwei Läufe, identisch
/// bis auf einen Faktor — den Bildschirm. **Gesperrt** war Folge 1 um 13:49:19 fertig, und eine
/// Sekunde später standen **beide** Folgeversuche auf `dl-noStart outcome=failed:sourceUnavailable`;
/// die Warteschlange war leer. **Wach** war Folge 1 um 13:59:09 fertig, und in derselben Sekunde
/// liefen `dl-synth`, `dl-begun` und `dl-start` für die nächste Folge. Wer eine Staffel einreiht und
/// das Telefon weglegt, bekam damit genau eine Folge; alles danach stand am Morgen auf
/// „Fehlgeschlagen".
///
/// **Was dieser PR repariert — und was nicht.** Repariert wird die *Deutung* des Lesefehlers: Ein
/// schweigender Schlüsselbund heißt nicht „die Zugangsdaten fehlen", sondern „ich konnte nicht
/// nachsehen". Die Zeile wartet danach, statt zu sterben. **Nicht** repariert wird hier, dass der
/// Schlüsselbund bei gesperrtem Gerät überhaupt schweigt — das ist PR 2 (Accessibility samt
/// Wanderung der Bestandsdaten). Nach PR 1 allein läuft die Staffel also erst weiter, wenn das
/// Gerät das nächste Mal entsperrt wird; sie ist aber nicht mehr verloren.
///
/// **Kein neuer Zustand und keine neue Zelle in der Übergangstabelle.** Der Weg, den eine solche
/// Zeile nimmt, existiert bereits: `SourceLookup.unavailable` beantwortet dieselbe Frage für den
/// Quellen-Datensatz („das Lesen ist gescheitert, das sagt nichts über die Sache aus") und endet in
/// `settleAttemptWithoutTask` samt `ClaimOutcome.transientFailure`. Der Schlüsselbund nimmt jetzt
/// denselben Ausgang.
@Suite struct DownloadCredentialUnavailableTests {

    private let ziel = URL(string: "https://host.invalid/folge.mp4")!

    @Test func aLockedKeychainLeavesTheRowWaitingInsteadOfFailing() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let zeile = try await harness.enqueue(streamID: "folge-5")
        await harness.resolver.setResult(.failure(.credentialUnavailable(errSecInteractionNotAllowed)))
        await harness.coordinator.networkClassChanged(.unrestricted)

        // **Erst den Beleg, dann die Aussage.** „Steht in der Warteschlange" trifft schon zu,
        // BEVOR der Scheduler die Zeile überhaupt angefasst hat — eine Prüfung darauf allein wäre
        // grün, ohne irgendetwas zu belegen. Dieselbe Lehre steht am Zähler von
        // `SourceProviderFake`. Deshalb zuerst: Der Start wurde wirklich versucht, und die Zeile
        // hat sich danach beruhigt.
        await waitUntil("Der Start wurde wirklich versucht") {
            await harness.resolver.callCount >= 1
        }
        await waitUntil("Die Zeile hat sich beruhigt") {
            guard let snapshot = try? await harness.snapshot(zeile.id) else { return false }
            return snapshot.status == .queued || snapshot.status == .failed
        }
        let wartend = try #require(try await harness.snapshot(zeile.id))
        // **Der Kern:** nicht `.failed`, und ohne Fehlergrund — die App behauptet nichts über eine
        // Quelle, in die sie gar nicht hineingesehen hat.
        #expect(wartend.status == .queued)
        #expect(wartend.failureReason == nil)
        // Kein Systemauftrag ist dabei entstanden; der Transfer-Platz ist frei geblieben.
        #expect(await harness.transport.begunAttempts.isEmpty)
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func theRowStartsOnceTheKeychainAnswersAgain() async throws {
        // **Ohne diesen Test verspräche der obige zu wenig.** „Nicht gescheitert" wäre wertlos,
        // wenn die Zeile danach für immer liegen bliebe — genau das ist der Unterschied zwischen
        // einem Rückfall und einer zweiten Sackgasse. Der Wecker aus `armQueueRetry` holt sie
        // zurück, sobald der Schlüsselbund wieder antwortet.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let zeile = try await harness.enqueue(streamID: "folge-5")
        await harness.resolver.setResult(.failure(.credentialUnavailable(errSecInteractionNotAllowed)))
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Der Start wurde wirklich versucht") {
            await harness.resolver.callCount >= 1
        }
        await waitUntil("Die Zeile hat sich beruhigt und wartet") {
            guard let snapshot = try? await harness.snapshot(zeile.id) else { return false }
            return snapshot.status == .queued || snapshot.status == .failed
        }
        #expect(try await harness.snapshot(zeile.id)?.status == .queued)

        // Das Gerät wird entsperrt: Der Schlüsselbund antwortet wieder.
        await harness.resolver.setResult(.success(ziel))
        await harness.deadlines.fire()

        await waitUntil("Die Zeile läuft von allein an") {
            (try? await harness.snapshot(zeile.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(zeile.id)?.status == .downloading)
        #expect(await harness.transport.begunAttempts.count == 1)
    }

    @Test func genuinelyMissingCredentialsStillFailVisibly() async throws {
        // **Die Gegenprobe, ohne die dieser PR zu viel verspräche.** Wenn ein Lesefehler künftig
        // wiederholbar ist, darf daraus nicht folgen, dass *jeder* Fehler wiederholbar wird. Fehlt
        // das Secret wirklich — gelöschte Quelle, nie eingegebenes Passwort —, ist Warten die
        // falsche Auskunft: Es kommt niemand, der es einträgt, und die Zeile hinge stumm für immer.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let zeile = try await harness.enqueue(streamID: "folge-5")
        await harness.resolver.setResult(.failure(.missingCredential))
        await harness.coordinator.networkClassChanged(.unrestricted)

        await waitUntil("Die Zeile scheitert sichtbar") {
            (try? await harness.snapshot(zeile.id))?.status == .failed
        }
        #expect(try await harness.snapshot(zeile.id)?.failureReason == .sourceUnavailable)
    }
}
