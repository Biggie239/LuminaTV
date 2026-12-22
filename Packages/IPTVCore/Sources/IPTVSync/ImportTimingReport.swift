import Foundation
import IPTVModels
import IPTVProviders
import Synchronization

/// Die Phasen, in die ein Import zerlegt gemessen wird (B-788).
///
/// **Bei der EPG-Stufe steckt das Lesen im `schreiben`.** Dort speist der XMLTV-Parser den
/// Datenbankschreiber im Strom (`replaceProgrammes(streamingFromFeeds:)`); die beiden
/// auseinanderzuziehen hieße, die Strom-Verarbeitung für eine Messung aufzubrechen und den
/// Speicherbedarf einer sechsstelligen Sendungsmenge in Kauf zu nehmen. Die EPG-Stufe meldet
/// deshalb kein `lesen` — eine getrennte Zahl zu melden, die diese Trennung gar nicht vollzieht,
/// wäre Scheinpräzision.
public enum ImportTimingPhase: String, Sendable, CaseIterable {
    /// Anmeldung beim Anbieter — nur der Xtream-Weg kennt sie.
    case anmelden
    /// Rohe Bytes über die Leitung.
    case holen
    /// Einen gepackten Programmführer auspacken — **nur** die EPG-Stufe kennt diese Phase.
    ///
    /// Bewusst nicht unter `lesen` mitgezählt: Anbieter liefern XMLTV oft gzip-gepackt, und ein
    /// dreistellig-megabytiges Auspacken unter demselben Namen wie „JSON dekodieren" abzulegen
    /// hieße, zwei ganz verschiedene Kosten unter einer Zahl zu verstecken.
    case entpacken
    /// Die Antwort in Werte verwandeln (M3U-Text, JSON).
    case lesen
    /// Anbieterwerte auf die eigenen Modelle abbilden.
    case umformen
    /// In die Datenbank schreiben.
    case schreiben
}

/// Welcher der grundverschiedenen Importwege gemessen wurde (B-788, Befund B2).
///
/// M3U lädt **eine** große Textdatei am Stück, Xtream stellt für Anmeldung, Kategorien, Live,
/// Filme und Serien je eine eigene Anfrage. Eine gemeinsame Zahl je Anbieter, ohne diese
/// Unterscheidung, wären zwei Messungen in einem Topf.
public enum ImportTimingRoute: String, Sendable {
    case m3u
    case xtream
    /// Stalker hat noch keinen Importpfad — der Lauf endet sofort mit einem Fehler. Die Zeile
    /// erscheint trotzdem und belegt genau das, statt den Lauf spurlos verschwinden zu lassen.
    case stalker

    public init(_ kind: SourceKind) {
        switch kind {
        case .m3uURL: self = .m3u
        case .xtream: self = .xtream
        case .stalker: self = .stalker
        }
    }
}

extension ImportStage {
    /// Kurzname für die Protokollzeile. Bewusst eigenständig statt `String(describing:)`: Ein
    /// späteres Umbenennen eines `case` darf das Format der Messzeilen nicht still verschieben,
    /// sonst passen alte und neue Messreihen nicht mehr zusammen.
    var timingName: String {
        switch self {
        case .channels: "live"
        case .vod: "filme"
        case .series: "serien"
        case .epg: "epg"
        }
    }

    /// Reihenfolge der Stufen in der Protokollzeile — dieselbe, in der der Import sie durchläuft.
    static let timingOrder: [ImportStage] = [.channels, .vod, .series, .epg]
}

/// Das Ergebnis **eines** Importlaufs als Wert (B-788) — Muster wie `PlaybackStartupReport`.
///
/// **ADR 0002 (hart):** In der Zeile stehen ausschließlich die Quellen-UUID, der Weg, das
/// Ergebnis, Dauern und Anzahlen. Keine Adresse, kein Titel, kein Zugangsdatum. Die UUID steht
/// im Importprotokoll ohnehin schon als `privacy: .public`.
public struct ImportTimingReport: Sendable, Equatable {
    /// Wie der Lauf geendet hat. **Alle drei Ausgänge schreiben eine Zeile** — gerade die
    /// abgebrochenen und gescheiterten Läufe sind die interessanten; eine Messung, die nur bei
    /// Erfolg schreibt, verschweigt genau die teuren Fälle.
    public enum Outcome: String, Sendable {
        case ok
        case fehler
        case abbruch
    }

    /// Eine gemessene Phase einer Stufe.
    public struct Entry: Sendable, Equatable {
        public let stage: ImportStage
        public let phase: ImportTimingPhase
        public let milliseconds: Int
    }

    public let sourceID: UUID
    public let route: ImportTimingRoute
    public let outcome: Outcome
    public let totalMilliseconds: Int
    /// Bereits in Laufreihenfolge sortiert (Stufe, dann Phase).
    public let entries: [Entry]
    /// Anzahl geschriebener Einträge je Stufe — ohne sie ließe sich aus zwei Gesamtzahlen nur
    /// raten, ob ein Weg langsamer ist oder bloß mehr Inhalt hat (Plan, Risiko 2).
    public let counts: [ImportStage: Int]

    public init(
        sourceID: UUID,
        route: ImportTimingRoute,
        outcome: Outcome,
        totalMilliseconds: Int,
        entries: [Entry],
        counts: [ImportStage: Int]
    ) {
        self.sourceID = sourceID
        self.route = route
        self.outcome = outcome
        self.totalMilliseconds = totalMilliseconds
        self.entries = entries
        self.counts = counts
    }

    /// Maschinenlesbar in `schlüssel=wert`-Form, eine Zeile je Import.
    ///
    /// Nicht gemessene Phasen fehlen, statt als `0` zu erscheinen — eine Null behauptete, die
    /// Phase habe keine Zeit gekostet, während sie in Wahrheit gar nicht stattgefunden hat
    /// (der M3U-Weg kennt kein `anmelden`, der Xtream-Weg keine Filme ohne Anbieterunterstützung).
    public var logMessage: String {
        var teile = [
            "import-timing",
            "quelle=\(sourceID.uuidString)",
            "weg=\(route.rawValue)",
            "ergebnis=\(outcome.rawValue)",
            "gesamtMs=\(totalMilliseconds)",
        ]
        for stage in ImportStage.timingOrder {
            for entry in entries where entry.stage == stage {
                teile.append("\(stage.timingName).\(entry.phase.rawValue)Ms=\(entry.milliseconds)")
            }
            if let count = counts[stage] {
                teile.append("\(stage.timingName).n=\(count)")
            }
        }
        return teile.joined(separator: " ")
    }
}

/// Sammelt die Phasendauern **eines** Importlaufs ein (B-788).
///
/// **Ein Zähler je Lauf, nicht je Importeur.** Er entsteht in `SourceImporter.import(_:)` und
/// stirbt mit ihm. Ein am Importeur gespeicherter Zähler würde bei einem zweiten Aufruf desselben
/// Importeurs weiterzählen und zwei Läufe zu einer Zahl verschmelzen.
///
/// `Mutex` statt `actor` (Muster wie `ActivityQuiesce`): Die Beiträge kommen aus verschiedenen
/// Kontexten, sind aber winzig und dürfen keinen Wartepunkt in den gemessenen Ablauf einziehen —
/// eine Messung, die den Ablauf verlangsamt, misst sich selbst mit.
public final class ImportTimingRecorder: Sendable {
    private struct State {
        var durations: [ImportStage: [ImportTimingPhase: Duration]] = [:]
        var counts: [ImportStage: Int] = [:]
        /// Der bereits gemeldete Bericht — der Merker, der „genau eine Zeile je Lauf" trägt.
        var reported: ImportTimingReport?
    }

    private let box = Mutex(State())
    private let clock = ContinuousClock()
    private let began: ContinuousClock.Instant
    private let sourceID: UUID
    private let route: ImportTimingRoute

    public init(sourceID: UUID, route: ImportTimingRoute) {
        self.sourceID = sourceID
        self.route = route
        began = ContinuousClock().now
    }

    /// Bucht eine Dauer auf (Stufe, Phase). Mehrfache Beiträge derselben Phase **addieren sich** —
    /// der Xtream-Weg holt je Stufe die Kategorien und die Streams in zwei Anfragen, und die
    /// Frage lautet „wie viel Zeit ging in dieser Stufe ins Netz", nicht „wie lang war die
    /// längste Einzelanfrage".
    public func add(stage: ImportStage, phase: ImportTimingPhase, duration: Duration) {
        box.withLock { state in
            state.durations[stage, default: [:]][phase, default: .zero] += duration
        }
    }

    /// Hält fest, wie viele Einträge eine Stufe geschrieben hat.
    public func note(stage: ImportStage, count: Int) {
        box.withLock { $0.counts[stage] = count }
    }

    /// Ein an **eine** Stufe gebundener Empfänger für die Anbieter-Clients.
    ///
    /// So muss der Client nicht wissen, für welche Stufe er gerade arbeitet — und es gibt keinen
    /// veränderlichen „aktuelle Stufe"-Merker, der bei nebenläufigen Abrufen still in den
    /// falschen Topf buchen könnte. Die Zuordnung ist an der Aufrufstelle festgeschrieben.
    public func sink(for stage: ImportStage) -> ProviderTimingSink {
        { [self] phase, duration in
            add(stage: stage, phase: phase == .holen ? .holen : .lesen, duration: duration)
        }
    }

    /// Misst `body` und bucht die Dauer auf (Stufe, Phase) — auch wenn `body` wirft.
    public func measure<T>(
        stage: ImportStage,
        phase: ImportTimingPhase,
        _ body: () async throws -> T
    ) async rethrows -> T {
        try await PhaseTiming.measure({ add(stage: stage, phase: phase, duration: $0) }, body)
    }

    /// Synchrone Schwester von `measure` — für Umformen und Zerlegen.
    public func measureSync<T>(
        stage: ImportStage,
        phase: ImportTimingPhase,
        _ body: () throws -> T
    ) rethrows -> T {
        try PhaseTiming.measureSync({ add(stage: stage, phase: phase, duration: $0) }, body)
    }

    /// **Schließt den Lauf ab, schreibt seine Zeile und liefert den Bericht.**
    ///
    /// Weitere Aufrufe sind No-ops und geben den bereits gemeldeten Bericht zurück — ein Lauf
    /// ergibt genau eine Zeile. Der Vertrag liegt bewusst **hier** und nicht bei den Aufrufern
    /// (Code-Judo): Über `SourceImporter.import` verteilt war er eine
    /// Disziplin, die jeder künftige frühe Fehlerpfad wieder umgehen konnte. Dasselbe Muster wie
    /// `PlaybackStartupProbe.finish` (B-580).
    @discardableResult
    public func report(outcome: ImportTimingReport.Outcome) -> ImportTimingReport {
        let (bericht, istErsterAbschluss) = box.withLock { state -> (ImportTimingReport, Bool) in
            if let bereits = state.reported { return (bereits, false) }
            let neu = buildReport(outcome: outcome, from: state)
            state.reported = neu
            return (neu, true)
        }
        // Protokolliert wird AUSSERHALB der Sperre — ein `os.Logger`-Aufruf gehört nicht unter
        // eine Sperre, die auch der gemessene Ablauf nimmt. Wer als Zweiter kommt, schreibt
        // nichts: Ob er der Erste war, entscheidet der Merker unter der Sperre, nicht die
        // Reihenfolge davor. Zwei Ausgänge können sich in einem Abbruchrennen überholen.
        if istErsterAbschluss {
            Log.sourceImporter.info("\(bericht.logMessage, privacy: .public)")
        }
        return bericht
    }

    /// Der bereits gemeldete Bericht, oder `nil`, wenn dieser Lauf nie abgeschlossen wurde.
    /// Modulintern: Ein Test belegt damit, dass die **tatsächliche** Meldestelle gelaufen ist —
    /// eine Prüfung nur gegen die Ausgangs-Zuordnung deckt sie nicht ab.
    var reportedReport: ImportTimingReport? { box.withLock { $0.reported } }

    private func buildReport(
        outcome: ImportTimingReport.Outcome, from state: State
    ) -> ImportTimingReport {
        let total = began.duration(to: clock.now)
        var entries: [ImportTimingReport.Entry] = []
        for stage in ImportStage.timingOrder {
            guard let phases = state.durations[stage] else { continue }
            for phase in ImportTimingPhase.allCases {
                guard let duration = phases[phase] else { continue }
                entries.append(
                    ImportTimingReport.Entry(
                        stage: stage, phase: phase, milliseconds: Self.milliseconds(duration)
                    )
                )
            }
        }
        return ImportTimingReport(
            sourceID: sourceID,
            route: route,
            outcome: outcome,
            totalMilliseconds: Self.milliseconds(total),
            entries: entries,
            counts: state.counts
        )
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
    }
}
