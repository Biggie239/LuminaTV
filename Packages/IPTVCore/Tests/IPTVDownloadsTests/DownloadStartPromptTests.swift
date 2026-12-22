import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Start-Entscheidung (B-624, PR 5).
///
/// Die Zusage dieser Suite: **Eine Mobilfunk-Rückfrage erscheint nur, wenn sie wirklich Geld
/// kosten kann** — jede überflüssige Rückfrage erzieht dazu, Dialoge wegzutippen.
///
/// Die zweite Zusage betraf die Warnschwellen der Größenwarnung. Sie ist mit B-656 entfallen; die
/// Tests dazu sind unten durch den Beleg ersetzt, dass **keine** Größe mehr einen Dialog auslöst.
@Suite struct DownloadStartPromptTests {

    private let large: Int64 = 2_000 * 1_000_000
    private let medium: Int64 = 300 * 1_000_000
    private let small: Int64 = 50 * 1_000_000

    // MARK: - Die Rückfrage erscheint genau dann, wenn sie muss

    @Test func theCellularQuestionAppearsOnlyOnAnExpensivePathWithoutPermission() {
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: small, networkClass: .expensive
        ) == .askCellular(expectedByteCount: small))

        // Mit Freigabe wird nicht erneut gefragt — die Nutzerin hat bereits zugestimmt.
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: true, expectedByteCount: small, networkClass: .expensive
        ) == .start(allowsCellular: true))

        // Im WLAN kostet nichts extra.
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: small, networkClass: .unrestricted
        ) == .start(allowsCellular: false))
    }

    @Test func anUnknownSizeStillAsksBeforeSpendingData() {
        // Die Größe fehlt oft. Sie NICHT zu kennen ist kein Grund, die Frage zu unterlassen —
        // teuer ist der Pfad trotzdem. Der Dialog nennt dann eben keine Zahl.
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: nil, networkClass: .expensive
        ) == .askCellular(expectedByteCount: nil))
    }

    // MARK: - Unbekannte und fehlende Netzlage

    @Test func anUnknownNetworkClassNeverClaimsAnything() {
        // Vor der ersten Pfadmeldung wüsste eine Rückfrage nicht, wovon sie redet. Die
        // Warteschlange läuft ohnehin erst an, wenn die Lage bekannt ist.
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: large, networkClass: nil
        ) == .start(allowsCellular: false))
    }

    @Test func beingOfflineIsNotExpensive() {
        // Ohne Netz kostet nichts etwas; der Auftrag wartet einfach.
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: large, networkClass: .offline
        ) == .start(allowsCellular: false))
    }

    // MARK: - Keine Größenwarnung mehr (B-656)

    /// **Keine Größe löst noch einen Dialog aus** — auch die vormals größte nicht.
    ///
    /// Der Test läuft über beide alten Schwellen (200 MB im Mobilfunk, 1 GB im WLAN) und über eine
    /// Größe weit darüber. Vorher warnte jede dieser Kombinationen; jetzt wird eingereiht.
    @Test func noSizeProducesADialogAnymore() {
        for bytes: Int64? in [nil, 0, small, medium, large, 50_000 * 1_000_000] {
            #expect(DownloadStartPromptPlan.prompt(
                allowsCellular: false, expectedByteCount: bytes, networkClass: .unrestricted
            ) == .start(allowsCellular: false))
            // Im Mobilfunk MIT Freigabe: früher die 200-MB-Schwelle, jetzt ebenfalls nur noch Start.
            #expect(DownloadStartPromptPlan.prompt(
                allowsCellular: true, expectedByteCount: bytes, networkClass: .expensive
            ) == .start(allowsCellular: true))
        }
    }

    /// Die Gegenprobe zur Zeile darüber: Die eine Rückfrage, die bleibt, hängt **nicht** an der
    /// Größe. Sie erscheint bei jeder — auch bei der winzigen und bei der unbekannten.
    @Test func theCellularQuestionDoesNotDependOnSize() {
        for bytes: Int64? in [nil, 0, small, large] {
            #expect(DownloadStartPromptPlan.prompt(
                allowsCellular: false, expectedByteCount: bytes, networkClass: .expensive
            ) == .askCellular(expectedByteCount: bytes))
        }
    }

    @Test func aRetryUsesItsPreviouslyMeasuredContextForThePrompt() {
        let measuredSize: Int64 = 300 * 1_000_000
        let download = OfflineDownload(
            streamID: "retry", sourceID: UUID(), kind: .vod,
            displayTitle: "Retry", allowsCellular: true
        )
        let attempt = DownloadAttempt(downloadID: download.id, status: .failed)
        attempt.expectedByteCount = measuredSize
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID

        // Der gemessene Kontext wird weiterhin vollständig zurückgespeist — er entscheidet nur
        // nichts mehr über einen Größendialog, sondern nur noch über die Netzfrage (B-656).
        #expect(DownloadStartPromptPlan.promptForRetry(
            download: DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt]),
            networkClass: .expensive
        ) == .start(allowsCellular: true))
    }

    // MARK: - Die Freigabe wird durchgereicht, nie erfunden

    @Test func theDecisionCarriesThePermissionItWasGiven() {
        // Ein Prompt darf die Freigabe nicht stillschweigend setzen — sonst startete ein Download
        // im Mobilfunk, den niemand freigegeben hat.
        for networkClass: DownloadNetworkClass? in [nil, .offline, .unrestricted, .expensive] {
            let prompt = DownloadStartPromptPlan.prompt(
                allowsCellular: false, expectedByteCount: small, networkClass: networkClass
            )
            if case let .start(allowsCellular) = prompt {
                #expect(allowsCellular == false)
            }
        }
    }
}

/// Die dauerhaften Einstellungen (B-624, PR 5 — Nutzerwunsch 2026-08-05).
///
/// Der Schalter ist ein **Verzicht auf eine Rückfrage, keine neue Fähigkeit**. Die Tests halten
/// genau das fest: Was die App ohne die Einstellung nicht täte, tut sie auch mit ihr nicht.
///
/// Der zweite Wunsch (`suppressesSizeWarning`) ist mit der Größenwarnung entfallen (B-656).
@Suite struct DownloadStartPreferencesTests {

    private let large: Int64 = 2_000 * 1_000_000

    @Test func permanentCellularPermissionSkipsTheQuestion() {
        #expect(DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: 50_000_000, networkClass: .expensive,
            preferences: DownloadStartPreferences(alwaysAllowsCellular: true)
        ) == .start(allowsCellular: true))
    }

    @Test func thePermissionIsPassedOnToTheDownloadItself() {
        // **Der Kern:** Die Freigabe darf nicht nur den Dialog unterdrücken. Ohne Weitergabe an
        // den Auftrag bliebe die Zeile im Mobilfunk liegen — die Nutzerin hätte den Dialog
        // abgeschaltet und bekäme statt eines Downloads gar nichts.
        guard case let .start(allowsCellular) = DownloadStartPromptPlan.prompt(
            allowsCellular: false, expectedByteCount: nil, networkClass: .expensive,
            preferences: DownloadStartPreferences(alwaysAllowsCellular: true)
        ) else {
            Issue.record("Mit dauerhafter Freigabe darf nicht gefragt werden.")
            return
        }
        #expect(allowsCellular)
    }

    /// **Die Freigabe wirkt in JEDER Netzlage gleich** — die frühere Fassung dieses Tests hieß
    /// `bothTogetherNeverAskAnything` und brauchte dafür zwei Schalter. Seit B-656 genügt einer.
    @Test func thePermissionSilencesTheQuestionInEveryNetworkClass() {
        let preferences = DownloadStartPreferences(alwaysAllowsCellular: true)
        for networkClass: DownloadNetworkClass? in [nil, .offline, .unrestricted, .expensive] {
            #expect(DownloadStartPromptPlan.prompt(
                allowsCellular: false, expectedByteCount: large, networkClass: networkClass,
                preferences: preferences
            ) == .start(allowsCellular: true))
        }
    }

    @Test func theDefaultAsksEveryTime() {
        // Voreinstellung ist und bleibt: fragen. Eine Kosten-Entscheidung darf nicht durch einen
        // Standardwert getroffen werden.
        #expect(DownloadStartPreferences.askEveryTime.alwaysAllowsCellular == false)
    }
}
