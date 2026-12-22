import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-683: die rohen Pfadeigenschaften, bevor daraus eine Netzklasse wird.
///
/// Prüfbar ist hier genau eine Sache — **ob eine Meldung als neu gilt**. Die Protokollausgabe
/// selbst ist es nicht, deshalb ist die Unterdrückung als Rückgabewert gebaut und nicht als
/// stiller Seiteneffekt (Lehre aus B-679).
@Suite struct DownloadPathDiagnosticsTests {

    private func facts(
        satisfied: Bool = true, expensive: Bool = false, constrained: Bool = false,
        cellular: Bool = false, wifi: Bool = true, wired: Bool = false, other: Bool = false
    ) -> DownloadPathFacts {
        DownloadPathFacts(
            satisfied: satisfied, expensive: expensive, constrained: constrained,
            cellular: cellular, wifi: wifi, wired: wired, other: other
        )
    }

    /// Die erste Meldung ist immer neu — sonst bliebe der Anfangszustand unsichtbar.
    @Test func theFirstObservationIsAlwaysNew() {
        let diagnostics = DownloadPathDiagnostics()

        #expect(diagnostics.observe(facts(), derived: .unrestricted))
    }

    /// **Der eigentliche Zweck:** Im Leerlauf trafen Pfadmeldungen alle paar Sekunden ein. Eine
    /// unveränderte Meldung darf keine Zeile erzeugen.
    @Test func anUnchangedObservationIsSuppressed() {
        let diagnostics = DownloadPathDiagnostics()
        _ = diagnostics.observe(facts(), derived: .unrestricted)

        #expect(!diagnostics.observe(facts(), derived: .unrestricted))
        #expect(!diagnostics.observe(facts(), derived: .unrestricted))
    }

    /// Ein Netzwechsel muss durchkommen — er ist der Anlass, aus dem die Zeile existiert.
    @Test func aChangedClassIsReported() {
        let diagnostics = DownloadPathDiagnostics()
        _ = diagnostics.observe(facts(), derived: .unrestricted)

        #expect(diagnostics.observe(
            facts(expensive: true, cellular: true, wifi: false), derived: .expensive
        ))
    }

    /// **Der Fall, für den die Zeile gebaut wurde (B-683):** Die abgeleitete Klasse bleibt gleich,
    /// aber die rohen Eigenschaften ändern sich. Wer nur die Klasse vergliche, sähe hier nichts —
    /// und genau dieser Unterschied soll den Verdacht mit dem Messkabel entscheiden.
    @Test func sameClassButDifferentFactsIsStillReported() {
        let diagnostics = DownloadPathDiagnostics()
        _ = diagnostics.observe(facts(wifi: true), derived: .unrestricted)

        // Kein WLAN mehr, dafür Mobilfunk UND eine kabelgebundene Schnittstelle — die Ableitung
        // fällt trotzdem auf `unrestricted`, weil der Pfad nicht als teuer gilt.
        #expect(diagnostics.observe(
            facts(cellular: true, wifi: false, wired: true), derived: .unrestricted
        ))
    }

    /// Zurück zum vorherigen Stand ist ebenfalls eine Änderung — sonst verschwiege die Spur die
    /// Rückkehr ins WLAN.
    @Test func returningToAPreviousStateIsReportedAgain() {
        let diagnostics = DownloadPathDiagnostics()
        _ = diagnostics.observe(facts(), derived: .unrestricted)
        _ = diagnostics.observe(
            facts(expensive: true, cellular: true, wifi: false), derived: .expensive
        )

        #expect(diagnostics.observe(facts(), derived: .unrestricted))
    }

    /// Offline ist ein eigener Zustand und darf nicht mit „nicht teuer" verschmelzen.
    @Test func anUnsatisfiedPathIsItsOwnObservation() {
        let diagnostics = DownloadPathDiagnostics()
        _ = diagnostics.observe(facts(), derived: .unrestricted)

        #expect(diagnostics.observe(
            facts(satisfied: false, wifi: false), derived: .offline
        ))
    }
}
