import Foundation
import IPTVModels

/// Eine Kategorie-Zeile der Übersicht „Inhalt" (B-906, Plan 4.1).
public struct ContentOverviewRow: Sendable, Equatable, Identifiable {
    /// Wie das Schloss einer Zeile steht. Zustände gehören in Worte, nie nur in ein Symbol.
    public enum LockState: Sendable, Equatable {
        /// Nicht gesperrt (auch: kein Jugendschutz, oder der Sperrstand zeigt keine Schloss-Wörter).
        case none
        /// Ausdrücklich gesperrt.
        case locked
        /// Durch die Erkennung gesperrt.
        case recognized
        /// Erkannt, aber freigegeben.
        case recognizedReleased
    }

    /// Der gefaltete Schlüssel (ein leerer Titel ist derselbe Eimer wie `nil`).
    public let key: HiddenGroupKey
    /// Zahl der Sender der Kategorie, oder `nil` **vor der PIN** (greifende Sperre): Dort nennt die Zeile keine
    /// Zahl, damit sie nichts über Gesperrtes verrät (Nutzerentscheid 2026-11-28). Das Modell kann sie dann nicht zeigen.
    public let channelCount: Int?
    public let isHidden: Bool
    public let lockState: LockState
    /// Ob die Erkennung die Kategorie als Erwachsenen-Kategorie kennt — unabhängig davon, ob eine
    /// ausdrückliche Sperre sie überdeckt. Steuert, was „Schloss öffnen" zusätzlich tut. Unter
    /// greifender Sperre immer `false` (nichts über Gesperrtes verraten).
    public let isRecognized: Bool

    public var id: HiddenGroupKey { key }

    public init(
        key: HiddenGroupKey, channelCount: Int?, isHidden: Bool, lockState: LockState, isRecognized: Bool = false
    ) {
        self.key = key
        self.channelCount = channelCount
        self.isHidden = isHidden
        self.lockState = lockState
        self.isRecognized = isRecognized
    }
}

/// Ein Fenster der Übersicht (B-906, Plan 4.1). Die Gesamtzahl vor dem Sperrfilter verlässt den
/// Aktor nie — sie verriete die Zahl des Gesperrten.
public struct ContentOverviewListing: Sendable, Equatable {
    /// Standard-Seitengröße der Oberfläche.
    public static let pageSize = 100
    /// Größte Fenstergröße, die den Aktor verlässt (Regel 7).
    public static let maxWindow = 1_000

    public let rows: [ContentOverviewRow]
    public let offset: Int
    /// Anzahl der Zeilen **nach** dem Sperrfilter.
    public let totalCount: Int
    /// Anzahl der ausgeblendeten Zeilen nach dem Sperrfilter (über alle Fenster).
    public let hiddenCount: Int
    /// Nur bei offener Sitzung: gesperrte Kategorien, die es im Katalog nicht mehr gibt.
    public let staleLockedGroups: [HiddenGroupKey]
    /// Die Zeilen stammen aus einer flüchtigen Zählung (Altbestand ohne gespeicherte Gruppenaggregate,
    /// während ein Import läuft). Sie werden gezeigt, **geben aber nie eine Schreibfreigabe**: Auge,
    /// Sammelknöpfe und Schloss bleiben aus („Katalog wird aktualisiert").
    public let isProvisional: Bool

    public var hasMore: Bool { offset + rows.count < totalCount }

    public init(
        rows: [ContentOverviewRow], offset: Int, totalCount: Int, hiddenCount: Int,
        staleLockedGroups: [HiddenGroupKey] = [], isProvisional: Bool = false
    ) {
        self.rows = rows
        self.offset = offset
        self.totalCount = totalCount
        self.hiddenCount = hiddenCount
        self.staleLockedGroups = staleLockedGroups
        self.isProvisional = isProvisional
    }

    public static let empty = ContentOverviewListing(rows: [], offset: 0, totalCount: 0, hiddenCount: 0)
}
