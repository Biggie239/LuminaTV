import Foundation

/// Festes Stufenraster des Import-Vollbilds (B-970).
///
/// Bisher erschien eine Kapsel erst, wenn der Importer ihre Stufe meldete. Jetzt stehen alle
/// Stufen, die eine Quellenart überhaupt kennt, von Anfang an gleich groß im Raster: Xtream hat
/// vier (Live, Filme, Serien, Programmführer), M3U zwei (Kanäle, Programmführer). Die Ableitung
/// ist eine reine Funktion ohne Zustand; Controller und Importer bleiben unverändert.
///
/// Ehrlichkeit: „übersprungen“ bedeutet weiterhin einen Teilfehler oder einen unbrauchbaren
/// Programmführer und behält das Warnzeichen. Nur ein Programmführer, für den die Quelle schlicht
/// keine Adresse hat, heißt „entfällt“. Diese Aussage trägt erst das Ergebnis des Imports; bis
/// dahin heißt die Stufe neutral „wird geprüft“.
public enum ImportStageGrid {
    /// Eine Kapsel des Rasters.
    public enum Stage: Int, CaseIterable, Sendable, Hashable, Comparable {
        case channels
        case movies
        case series
        case guide

        /// Katalogstufen zählen in die Gesamtzahl; der Programmführer zählt Sendungen, keine Titel.
        public var isCatalog: Bool { self != .guide }

        public static func < (lhs: Stage, rhs: Stage) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Welche Stufen eine Quelle kennt.
    public enum Layout: Sendable, Equatable {
        /// Live, Filme, Serien, Programmführer.
        case xtream
        /// Kanäle (die ganze flache Liste) und Programmführer.
        case m3u
        /// Quellenart unbekannt: nur gemeldete Stufen, in fester Reihenfolge.
        case reportedOnly

        /// Die Stufen dieser Quellenart in Rasterreihenfolge.
        public var stages: [Stage] {
            switch self {
            case .xtream: [.channels, .movies, .series, .guide]
            case .m3u: [.channels, .guide]
            case .reportedOnly: []
            }
        }
    }

    /// Was der Importer bisher zu einer Stufe gemeldet hat.
    public enum Reported: Equatable, Sendable {
        case running(count: Int?)
        case done(count: Int)
        case skipped
    }

    /// Was über einen übersprungenen Programmführer bekannt ist.
    public enum GuideSkipKnowledge: Equatable, Sendable {
        /// Der Import läuft noch; der Grund steht erst im Ergebnis.
        case pending
        /// Das Ergebnis sagt: Die Quelle nennt keine Programmführer-Adresse.
        case noAddress
        /// Jeder andere Grund (Teilfehler, unbrauchbare oder fehlende eigene Adresse, Abbruch).
        case otherReason
    }

    /// Angezeigter Zustand einer Kapsel.
    public enum Status: Equatable, Sendable {
        case pending
        case running(count: Int?)
        case done(count: Int?)
        /// Teilfehler oder unbrauchbarer Programmführer: Warnzeichen.
        case skipped
        /// Programmführer übersprungen, Grund noch offen: neutral, ohne Warnzeichen.
        case checking
        /// Die Quelle hat keinen Programmführer: neutral, ohne Warnzeichen.
        case notApplicable
        /// Der Import endete, bevor diese Stufe begann.
        case notReached
        /// Der Import scheiterte, während diese Stufe lief.
        case interrupted
    }

    /// Lage des Laufs. Nach dem Lauf steht keine Stufe mehr in einem Zwischenzustand
    /// (wartend, läuft, wird geprüft): Jede bekommt einen Endstand.
    public enum RunState: Sendable, Equatable {
        case running
        case succeeded
        case failed
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public let stage: Stage
        public let status: Status
        public var id: Stage { stage }

        public init(stage: Stage, status: Status) {
            self.stage = stage
            self.status = status
        }
    }

    /// Rasterzeilen aus Quellenart, Meldungen und dem Wissen über einen übersprungenen Programmführer.
    ///
    /// Stufen der Quellenart stehen immer da; nicht gemeldete warten. Meldet der Importer eine Stufe,
    /// die die Quellenart nicht kennt, wird sie angehängt statt verschwiegen.
    public static func rows(
        layout: Layout,
        reported: [Stage: Reported],
        guideSkip: GuideSkipKnowledge,
        run: RunState = .running
    ) -> [Row] {
        var stages = layout.stages
        for stage in reported.keys.sorted() where !stages.contains(stage) {
            stages.append(stage)
        }
        return stages.map { stage in
            Row(stage: stage, status: settled(status(of: stage, reported: reported[stage], guideSkip: guideSkip), run: run))
        }
    }

    /// Was über einen übersprungenen Programmführer bekannt ist.
    ///
    /// - Parameters:
    ///   - summaryNoAddress: `nil`, solange kein Ergebnis der Quelle vorliegt; sonst, ob das Ergebnis
    ///     „keine Programmführer-Adresse“ meldet (ohne Teilfehler).
    ///   - isRunning: Der Import dieser Quelle läuft noch.
    /// Bei Xtream ist jeder übersprungene Programmführer ein Teilfehler; der Importer meldet dort
    /// keinen Adressgrund.
    public static func guideSkipKnowledge(layout: Layout, summaryNoAddress: Bool?, isRunning: Bool) -> GuideSkipKnowledge {
        if layout == .xtream { return .otherReason }
        if let summaryNoAddress { return summaryNoAddress ? .noAddress : .otherReason }
        return isRunning ? .pending : .otherReason
    }

    /// Gesamtzahl der geladenen Titel: nur Katalogstufen, nie die Sendungen des Programmführers.
    /// `nil`, solange noch kein Titel gemeldet wurde.
    public static func catalogCount(_ rows: [Row]) -> Int? {
        let total = rows.reduce(into: 0) { sum, row in
            guard row.stage.isCatalog else { return }
            switch row.status {
            case .done(let count), .running(let count): sum += count ?? 0
            case .pending, .skipped, .checking, .notApplicable, .notReached, .interrupted: break
            }
        }
        return total > 0 ? total : nil
    }

    /// Tatsächliche Spaltenzahl: die gewünschte, wenn das breiteste Element in eine Spalte passt,
    /// sonst eine. Die Breite des Elements muss vom Stand unabhängig sein (die Ansicht reserviert
    /// den längsten möglichen Text), sonst würde das Raster beim Fortschritt umklappen.
    public static func fittingColumns(widest: Double, available: Double, spacing: Double, wanted: Int) -> Int {
        let wanted = max(1, wanted)
        let needed = widest * Double(wanted) + spacing * Double(wanted - 1)
        return needed <= available ? wanted : 1
    }

    /// Spaltenzahl des Rasters: zwei Stufen nebeneinander, bei vier zwei Reihen à zwei.
    public static func columnCount(for rowCount: Int) -> Int {
        rowCount <= 1 ? 1 : 2
    }

    /// Endstand nach dem Lauf. Eine noch „laufende“ Stufe nach Erfolg ist ein verspätetes
    /// Abschlussereignis: Sie gilt als erledigt mit dem zuletzt gemeldeten Stand.
    private static func settled(_ status: Status, run: RunState) -> Status {
        switch (run, status) {
        case (.running, _): status
        case (_, .pending): .notReached
        case (.succeeded, .running(let count)): .done(count: count)
        case (.failed, .running): .interrupted
        case (_, .checking): .skipped
        case (_, .done), (_, .skipped), (_, .notApplicable), (_, .notReached), (_, .interrupted): status
        }
    }

    private static func status(of stage: Stage, reported: Reported?, guideSkip: GuideSkipKnowledge) -> Status {
        switch reported {
        case nil: return .pending
        case .running(let count): return .running(count: count)
        case .done(let count): return .done(count: count)
        case .skipped:
            guard stage == .guide else { return .skipped }
            switch guideSkip {
            case .pending: return .checking
            case .noAddress: return .notApplicable
            case .otherReason: return .skipped
            }
        }
    }
}
