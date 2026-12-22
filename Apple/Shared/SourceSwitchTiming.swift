import Foundation
import IPTVProviders
import os

/// **Die zweite Messklammer aus B-788: was nach dem Import passiert, bis die Startseite steht.**
///
/// Der Plan ging von *einer* Übergabe aus. Beim Bauen zeigte der Code **zwei** — und sie
/// unterscheiden sich grundlegend, weshalb sie auch getrennt gemessen werden:
///
/// * `nachImport` — die **erste** Quelle einer frischen Installation. `commitAfterImport` setzt
///   den Wert und ist damit fertig; danach baut sich die Startseite auf dem gewöhnlichen Weg auf.
///   Es gibt hier gar keine Vorbereitungsstufen, die man aufteilen könnte. Genau dieser Fall ist
///   „das Erste, was ein neuer Nutzer erlebt" aus B-788.
/// * `quellenwechsel` — jede weitere Quelle. Sie wird nicht automatisch aktiv; der Nutzer wechselt
///   auf sie, und dann läuft der vorbereitete Wechsel aus B-710 mit seinen zwei Stufen.
///
/// Beides in einen Topf zu werfen wäre der Fehler „zwei Variablen gleichzeitig": Der eine Weg
/// wartet auf einen Bildschirmaufbau, der andere zusätzlich auf Kategorien und Bilder.
enum SourceSwitchTimingKind: String, Sendable {
    case nachImport
    case quellenwechsel
}

/// Die Phasen des vorbereiteten Quellenwechsels. Der `nachImport`-Weg kennt keine davon — dort
/// gibt es nur die Gesamtspanne, und eine erfundene Aufteilung wäre Scheinpräzision.
enum SourceSwitchTimingPhase: String, Sendable, CaseIterable {
    /// Kategorien, Favoritenzahlen und Gruppen der Zielquelle lesen.
    case kategorien
    /// Auf die erste sichtbare Bildfläche warten.
    case bilder
}

/// Wie eine Übergabe geendet hat.
enum SourceSwitchTimingOutcome: String, Sendable {
    /// Die Startseite stand.
    case fertig
    /// Ein neuer Vorgang, ein Import oder ein Reset hat den laufenden abgeräumt.
    case abgebrochen
    /// Die Vorbereitung ist gescheitert; die App ist zur bisherigen Quelle zurückgekehrt.
    case fehlgeschlagen
}

/// Das Ergebnis **einer** Übergabe als Wert — Muster wie `ImportTimingReport` (B-788 PR 1).
///
/// **ADR 0002:** nur Quellen-UUID, Art, Ergebnis, Dauern. Keine Adresse, kein Titel.
struct SourceSwitchTimingReport: Sendable, Equatable {
    let sourceID: UUID
    let kind: SourceSwitchTimingKind
    let outcome: SourceSwitchTimingOutcome
    let totalMilliseconds: Int
    /// Nur der Wechselweg füllt das; nach einem Import bleibt es leer.
    let phases: [SourceSwitchTimingPhase: Int]

    /// Maschinenlesbar in `schlüssel=wert`-Form, eine Zeile je Übergabe. Nicht gemessene Phasen
    /// fehlen, statt als `0` zu erscheinen — eine Null behauptete, die Phase habe keine Zeit
    /// gekostet, während sie in Wahrheit gar nicht stattgefunden hat.
    var logMessage: String {
        var teile = [
            "uebergabe-timing",
            "quelle=\(sourceID.uuidString)",
            "art=\(kind.rawValue)",
            "ergebnis=\(outcome.rawValue)",
            "gesamtMs=\(totalMilliseconds)",
        ]
        for phase in SourceSwitchTimingPhase.allCases {
            guard let wert = phases[phase] else { continue }
            teile.append("\(phase.rawValue)Ms=\(wert)")
        }
        return teile.joined(separator: " ")
    }
}

/// Sammelt die Dauern **einer** Übergabe ein und schreibt am Ende genau eine Zeile (B-788 PR 2).
///
/// **Die Einmaligkeit liegt hier, nicht bei den Aufrufern** — dieselbe Lehre wie bei
/// `ImportTimingRecorder`. Der Wechselweg hat auffällig viele Ausgänge:
/// Erfolg, Fehlschlag, ein neuer Wechsel, ein dazwischenkommender Import, ein Reset. Als
/// Konvention über all diese Stellen verteilt wäre „genau eine Zeile" nicht zu halten.
///
/// **Der spezifischere Ausgang gewinnt, weil er zuerst kommt:** `fail` meldet `fehlgeschlagen`,
/// bevor es die Vorbereitung abräumt; der Abräumweg findet den Lauf dann bereits gemeldet vor und
/// schreibt nichts mehr. So braucht der gemeinsame Abbruchpfad keine Fallunterscheidung darüber,
/// warum er gerufen wurde.
///
/// `@MainActor` statt `Mutex` wie in PR 1: Der Koordinator ist selbst `@MainActor`, alle Beiträge
/// kommen von dort. Eine zusätzliche Sperre schützte hier nichts und verschleierte nur, dass es
/// keine Nebenläufigkeit gibt.
@MainActor
final class SourceSwitchTimingRecorder {
    private let clock = ContinuousClock()
    private let began: ContinuousClock.Instant
    private let sourceID: UUID
    /// Welche der beiden Übergaben gemessen wird. Lesbar, weil der Koordinator daran entscheidet,
    /// welches Ereignis sie beendet: Die `nachImport`-Klammer endet an der Meldung der
    /// Startseite, die des Wechsels an ihrem eigenen Abschluss.
    let kind: SourceSwitchTimingKind
    private var phases: [SourceSwitchTimingPhase: Duration] = [:]
    private(set) var reportedReport: SourceSwitchTimingReport?

    init(sourceID: UUID, kind: SourceSwitchTimingKind) {
        self.sourceID = sourceID
        self.kind = kind
        began = ContinuousClock().now
    }

    /// Ob dieser Lauf die Quelle betrifft, um die es gerade geht. Ein Bildschirmaufbau für eine
    /// andere Quelle darf die Übergabe nicht beenden.
    func belongs(to sourceID: UUID) -> Bool { self.sourceID == sourceID }

    /// Bucht eine Phasendauer. Mehrfache Beiträge **addieren sich**: Die Kategorienstufe startet
    /// sich selbst neu, wenn sich der Katalog mitten im Lauf ändert, und gefragt ist die Zeit, die
    /// insgesamt in diese Stufe ging — nicht die des letzten Anlaufs.
    func add(_ phase: SourceSwitchTimingPhase, _ duration: Duration) {
        phases[phase, default: .zero] += duration
    }

    /// Misst `body` und bucht die Dauer — auch wenn `body` wirft.
    func measure<T>(_ phase: SourceSwitchTimingPhase, _ body: () async throws -> T) async rethrows -> T {
        try await PhaseTiming.measure({ add(phase, $0) }, body)
    }

    /// Schließt die Übergabe ab und schreibt ihre Zeile. Weitere Aufrufe sind No-ops.
    @discardableResult
    func report(outcome: SourceSwitchTimingOutcome) -> SourceSwitchTimingReport {
        if let bereits = reportedReport { return bereits }
        let bericht = SourceSwitchTimingReport(
            sourceID: sourceID,
            kind: kind,
            outcome: outcome,
            totalMilliseconds: Self.milliseconds(began.duration(to: clock.now)),
            phases: phases.mapValues(Self.milliseconds)
        )
        reportedReport = bericht
        Log.sourceSwitch.info("\(bericht.logMessage, privacy: .public)")
        return bericht
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
    }
}

@MainActor
extension SourceSwitchTimingRecorder? {
    /// Misst eine Phase, auch wenn gerade **keine** Übergabe läuft — dann ohne Buchung.
    ///
    /// Die Stufen des Wechsels laufen nicht nur unter einer Übergabe: Ein Neustart der
    /// Kategorienstufe kann den Zähler bereits abgeräumt vorfinden. Ohne diesen Weg stünde an
    /// jeder Messstelle eine Fallunterscheidung, und die Arbeit dürfte nicht in einem `if` landen,
    /// das sie bei fehlender Messung überspringt — genau der Fehler, den eine Diagnose nie machen
    /// darf: das gemessene Verhalten davon abhängig zu machen, ob gemessen wird.
    func measuring<T>(
        _ phase: SourceSwitchTimingPhase, _ body: () async throws -> T
    ) async rethrows -> T {
        guard let self else { return try await body() }
        return try await self.measure(phase, body)
    }
}
