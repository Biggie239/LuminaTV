import Testing
import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Anzeige-Speicher und die Vorrangregel (B-678).
///
/// **Was hier auf dem Spiel steht:** Die sichtbare Zahl und die gespeicherte Zahl sind seit B-678
/// nicht mehr dieselbe. Genau daran hängt, dass der Balken flüssig bleibt, während die Datenbank
/// nur noch grob mitschreibt — und ebenso, dass daraus keine zweite Wahrheit über den Zustand
/// eines Downloads wird.
@MainActor
@Suite struct DownloadLiveProgressTests {

    /// **Ein Stand darf nie zurücklaufen.** Die Meldungen überqueren eine Isolationsgrenze, deren
    /// Ankunftsreihenfolge nicht zugesichert ist; ohne diese Regel könnte der Balken sichtbar
    /// zurückspringen.
    @Test func anOutOfOrderReportNeverMovesTheBarBackwards() {
        let speicher = DownloadLiveProgress()
        let versuch = UUID()
        speicher.record(bytes: 5_000_000, forAttempt: versuch)
        speicher.record(bytes: 3_000_000, forAttempt: versuch)
        #expect(speicher.bytes(forAttempt: versuch) == 5_000_000)
    }

    /// Negative Zahlen wären ein Zählfehler des Aufrufers und haben in einer Anzeige nichts zu
    /// suchen.
    @Test func negativeBytesAreIgnored() {
        let speicher = DownloadLiveProgress()
        let versuch = UUID()
        speicher.record(bytes: -1, forAttempt: versuch)
        #expect(speicher.bytes(forAttempt: versuch) == nil)
    }

    /// **Eine Meldung wird nie abgelehnt** — die Lehre aus drei Korrekturen an dieser Stelle.
    ///
    /// Jede Fassung, die Einträge ablehnte oder auf pünktliches Aufräumen von aussen angewiesen
    /// war, hatte irgendwo einen Weg, auf dem der Speicher volllief. Das hätte sich als „der
    /// Balken bewegt sich nicht mehr" gezeigt — Wochen nach der Ursache und ohne erkennbaren
    /// Zusammenhang.
    @Test func aNewReportIsNeverRejectedEvenWhenTheStoreIsFull() {
        let speicher = DownloadLiveProgress()
        for _ in 0..<(DownloadLiveProgress.trackedAttemptLimit * 3) {
            speicher.record(bytes: 1, forAttempt: UUID())
        }
        let frisch = UUID()
        speicher.record(bytes: 5, forAttempt: frisch)
        #expect(speicher.bytes(forAttempt: frisch) == 5)
    }

    /// **Verdrängt wird der am längsten stille Eintrag — nie der laufende Download.** Er meldet
    /// ständig und rutscht damit immer wieder nach vorn.
    @Test func theRunningDownloadIsNeverEvicted() {
        let speicher = DownloadLiveProgress()
        let laufend = UUID()
        var stand: Int64 = 0
        for runde in 0..<(DownloadLiveProgress.trackedAttemptLimit * 3) {
            stand += 1
            speicher.record(bytes: stand, forAttempt: laufend)
            speicher.record(bytes: 1, forAttempt: UUID())
            _ = runde
        }
        #expect(speicher.bytes(forAttempt: laufend) == stand)
    }

    /// Der Speicher wächst nicht über seinen Deckel hinaus — auch ohne jedes Aufräumen von aussen.
    @Test func theStoreNeverGrowsBeyondItsLimit() {
        let speicher = DownloadLiveProgress()
        var gesehen: [UUID] = []
        for _ in 0..<(DownloadLiveProgress.trackedAttemptLimit * 4) {
            let versuch = UUID()
            gesehen.append(versuch)
            speicher.record(bytes: 1, forAttempt: versuch)
        }
        let ueberlebende = gesehen.filter { speicher.bytes(forAttempt: $0) != nil }
        #expect(ueberlebende.count == DownloadLiveProgress.trackedAttemptLimit)
    }

    @Test func clearingRemovesTheAttempt() {
        let speicher = DownloadLiveProgress()
        let versuch = UUID()
        speicher.record(bytes: 7, forAttempt: versuch)
        speicher.clear(attempt: versuch)
        #expect(speicher.bytes(forAttempt: versuch) == nil)
    }

    // MARK: - Vorrangregel

    /// Der Live-Stand gilt nur für den Versuch, der aktuell an der Zeile hängt.
    @Test func theLiveValueWinsForTheCurrentAttempt() {
        let speicher = DownloadLiveProgress()
        let aktuell = UUID()
        speicher.record(bytes: 9_000_000, forAttempt: aktuell)
        #expect(DownloadProgressDisplay.bytes(
            live: speicher, currentAttemptID: aktuell, persisted: 1_000_000
        ) == 9_000_000)
    }

    /// **Ein überholter oder gehaltener Versuch erreicht die Zeile nicht.** Dieselbe Zusage, die
    /// der Schreibpfad ohnehin gibt — der Ersatzversuch bleibt unsichtbar, bis die atomare
    /// Rückkehr ihn zum aktuellen macht.
    @Test func aForeignAttemptNeverReachesTheRow() {
        let speicher = DownloadLiveProgress()
        speicher.record(bytes: 9_000_000, forAttempt: UUID())
        #expect(DownloadProgressDisplay.bytes(
            live: speicher, currentAttemptID: UUID(), persisted: 1_000_000
        ) == 1_000_000)
    }

    /// Nach einem Neustart gibt es keinen Live-Stand — dann antwortet die Datenbank.
    @Test func withoutALiveValueTheDatabaseAnswers() {
        #expect(DownloadProgressDisplay.bytes(
            live: nil, currentAttemptID: UUID(), persisted: 4_200
        ) == 4_200)
        #expect(DownloadProgressDisplay.bytes(
            live: DownloadLiveProgress(), currentAttemptID: nil, persisted: 4_200
        ) == 4_200)
    }

    /// **Der Abschluss darf den Balken nicht zurückwerfen.** Er schreibt die exakte Endgröße und
    /// räumt danach den Live-Eintrag; dazwischen läge sonst ein Augenblick mit dem älteren Wert.
    @Test func theFinalPersistedValueIsNeverUndercut() {
        let speicher = DownloadLiveProgress()
        let aktuell = UUID()
        speicher.record(bytes: 9_000_000, forAttempt: aktuell)
        #expect(DownloadProgressDisplay.bytes(
            live: speicher, currentAttemptID: aktuell, persisted: 10_000_000
        ) == 10_000_000)
    }
}
