import Foundation
import OSLog

/// B-580: Messung des Wiedergabestarts.
///
/// Bisher wurde Playback nur funktional abgenommen („spielt / spielt nicht"), nie gemessen. Dieser
/// Typ liefert je Startversuch **genau eine** strukturierte Protokollzeile plus ein Signpost-
/// Intervall, aufgeteilt in zwei Spannen:
///
/// * **Auflösen** — vom Öffnen des Players bis zur ermittelten Wiedergabe-Adresse.
/// * **Erstes Bild** — vom Laden der Engine bis zum ersten gemeldeten `.playing`.
///
/// **Warum diese Aufteilung und nicht „echtes erstes Bild":** AVKit und VLCKit melden intern an
/// unterschiedlichen Punkten. Ein pixelgenauer Erstbild-Vergleich zwischen beiden wäre
/// Scheinpräzision. Gemessen wird deshalb die vom App-Code wahrgenommene Startzeit — für beide
/// Engines identisch definiert, weil sie am selben Konsumenten (`statePublisher`) entsteht, und
/// zugleich genau das, was Nutzer als „Spinner weg, Bild da" erleben.
///
/// **ADR 0002 (hart):** In keiner Protokollzeile stehen Adressen, Titel oder Zugangsdaten — nur
/// Kategorien und Millisekunden.
public struct PlaybackStartupReport: Sendable, Equatable {
    public enum Outcome: String, Sendable {
        /// Erstes `.playing` erreicht.
        case playing
        /// Engine oder Auflösung hat abgebrochen.
        case failed
        /// Der Live-Start-Wächter (B-555) hat abgebrochen — zählt getrennt, sonst würde ein
        /// Abbruch als besonders langsamer Start in die Statistik wandern.
        case timeout
        /// Player wurde vor dem ersten Bild geschlossen.
        case cancelled
    }

    public let engineKind: String
    public let mediaKind: String
    public let streamType: String
    public let sourceKind: String
    public let resolveMilliseconds: Int?
    public let firstPlayMilliseconds: Int?
    public let outcome: Outcome

    public init(
        engineKind: String,
        mediaKind: String,
        streamType: String,
        sourceKind: String,
        resolveMilliseconds: Int?,
        firstPlayMilliseconds: Int?,
        outcome: Outcome
    ) {
        self.engineKind = engineKind
        self.mediaKind = mediaKind
        self.streamType = streamType
        self.sourceKind = sourceKind
        self.resolveMilliseconds = resolveMilliseconds
        self.firstPlayMilliseconds = firstPlayMilliseconds
        self.outcome = outcome
    }

    /// Bewusst maschinenlesbar in `schlüssel=wert`-Form: Die Auswertung erntet die Zeilen aus dem
    /// Geräteprotokoll und macht daraus eine Tabelle. Fehlende Spannen erscheinen als `-` statt
    /// als `0` — ein nicht gemessener Wert ist keine Null.
    public var logMessage: String {
        let resolve = resolveMilliseconds.map(String.init) ?? "-"
        let firstPlay = firstPlayMilliseconds.map(String.init) ?? "-"
        return "playback-start engine=\(engineKind) kind=\(mediaKind) stream=\(streamType) "
            + "source=\(sourceKind) resolveMs=\(resolve) firstPlayMs=\(firstPlay) "
            + "outcome=\(outcome.rawValue)"
    }
}

/// Nimmt die Zeitstempel eines einzelnen Startversuchs auf und meldet ihn genau einmal.
///
/// Bewusst dauerhaft im Code (Produktentscheid des Users, B-580): `OSSignposter` ist genau dafür
/// gebaut und kostet ohne laufendes Instruments praktisch nichts; die eine Info-Zeile je Start
/// ebenso. Damit ist jedes künftige Performance-Thema sofort messbar, statt die Messung jedes Mal
/// neu einzubauen.
@MainActor
public final class PlaybackStartupProbe {
    /// `nonisolated`, damit auch Protokollpunkte außerhalb des MainActors dasselbe Subsystem
    /// verwenden können (B-555-Diagnose) — eine Konstante braucht keine Isolation.
    public nonisolated static let subsystem = "de.lokalwerk.iptv.playback"

    private static let logger = Log.startup
    private static let signposter = OSSignposter(subsystem: subsystem, category: "Startup")

    private let clock = ContinuousClock()
    private let began: ContinuousClock.Instant
    private var resolved: ContinuousClock.Instant?
    private var engineBuilt: ContinuousClock.Instant?
    private var hasReported = false
    private let signpostID: OSSignpostID
    private let signpostState: OSSignpostIntervalState
    /// Einordnung des Starts. Sie steht erst fest, wenn die Adresse aufgelöst ist — bricht der
    /// Versuch vorher ab, bleibt bewusst `unbekannt` stehen, statt etwas zu erfinden.
    private var engineKind = "unbekannt"
    private var mediaKind = "unbekannt"
    private var streamType = "unbekannt"
    private var sourceKind = "unbekannt"

    /// `nil` nach PiP-Rückkehr: Dort findet weder Auflösen noch Laden statt, eine Messung wäre
    /// eine erfundene Null. Als Fabrikmethode, damit die Fallunterscheidung nicht in der ohnehin
    /// langen Startfunktion des Players landet.
    public static func forRealStart(isResume: Bool) -> PlaybackStartupProbe? {
        isResume ? nil : PlaybackStartupProbe()
    }

    public init() {
        began = clock.now
        signpostID = Self.signposter.makeSignpostID()
        signpostState = Self.signposter.beginInterval("PlaybackStart", id: signpostID)
    }

    /// Wiedergabe-Adresse steht fest.
    public func markResolved() {
        guard resolved == nil else { return }
        resolved = clock.now
        Self.signposter.emitEvent("Resolved", id: signpostID)
    }

    /// Engine ist erzeugt — ab hier läuft die Spanne bis zum ersten Bild.
    ///
    /// **Bewusst VOR `load()`:** Der VLC-Pfad parst dort synchron mit acht Sekunden Zeitlimit.
    /// Läge der Zeitstempel dahinter, fiele ausgerechnet der Hauptverdächtige für langsame
    /// VLC-Starts zwischen beide Spannen und würde von keiner gemessen (B-580).
    public func markEngineBuilt() {
        guard engineBuilt == nil else { return }
        engineBuilt = clock.now
        Self.signposter.emitEvent("EngineBuilt", id: signpostID)
    }

    /// Medien- und Quellenart stehen bereits VOR dem Auflösen fest und werden deshalb sofort
    /// festgehalten.
    ///
    /// B-580: Zuvor wurde alles erst nach dem Auflösen eingetragen. Scheiterte das
    /// Auflösen — genau der Fall, den das Audit bei langsamer oder gestörter Verbindung untersuchen
    /// soll —, landeten alle Fehlschläge als `unbekannt` in einem gemeinsamen Topf, und es war
    /// nicht mehr erkennbar, WELCHER Auflösungsweg scheitert.
    public func describeItem(mediaKind: String, sourceKind: String) {
        self.mediaKind = mediaKind
        self.sourceKind = sourceKind
    }

    /// Engine-Art und Stream-Typ ergeben sich erst aus der aufgelösten Adresse.
    public func describeEngine(engineKind: String, streamType: String) {
        self.engineKind = engineKind
        self.streamType = streamType
    }

    /// Meldet den Startversuch. Weitere Aufrufe sind No-ops — ein Startversuch ergibt genau eine
    /// Zeile, auch wenn Abbruch und Fehler kurz hintereinander eintreffen.
    public func finish(outcome: PlaybackStartupReport.Outcome) {
        guard !hasReported else { return }
        hasReported = true
        let now = clock.now
        let report = PlaybackStartupReport(
            engineKind: engineKind,
            mediaKind: mediaKind,
            streamType: streamType,
            sourceKind: sourceKind,
            resolveMilliseconds: resolved.map { Self.milliseconds(from: began, to: $0) },
            firstPlayMilliseconds: engineBuilt.map { Self.milliseconds(from: $0, to: now) },
            outcome: outcome
        )
        Self.signposter.endInterval("PlaybackStart", signpostState)
        Self.logger.info("\(report.logMessage, privacy: .public)")
    }

    /// Der Versuch scheiterte, bevor überhaupt eine Engine lief.
    public func finishBeforeEngine(cancelled: Bool) {
        finish(outcome: cancelled ? .cancelled : .failed)
    }

    /// Der Zustandsstrom endete, ohne dass je ein Bild kam. Der Abbruch durch den Live-Wächter
    /// (B-555) zählt getrennt — als Startzeit gewertet wären seine 15 Sekunden der langsamste
    /// „Start" der Messreihe und würden jeden Median verzerren.
    public func finishAfterStream(timedOut: Bool, engineFailed: Bool) {
        if timedOut {
            finish(outcome: .timeout)
            return
        }
        finish(outcome: engineFailed ? .failed : .cancelled)
    }

    private static func milliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Int {
        let duration = start.duration(to: end)
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
    }
}
