import Foundation
import IPTVEPG

/// Was eine Zelle des EPG-Rasters zeigt und in welcher Reihenfolge VoiceOver sie liest (B-878).
///
/// **Eine Quelle für Anzeige UND Ansage** (Lehre aus B-787, siehe `LiveProgrammePresentation`):
/// Die Oberfläche entscheidet nichts selbst, sie setzt Rohwerte in lokalisierte Texte um. Alle
/// Zeichenketten („Keine Programminfo", Uhrzeitformat, Ansagetexte) bleiben in der App; hier stehen
/// nur Flags, Zeitpunkte und Reihenfolgen. Die Marke „LÄUFT" und ihr Flag `showsRunningBadge` gibt es
/// seit B-898 R8b-1 nicht mehr (Nutzerentscheid N2 = b): Die laufende Zelle erkennt man an Jetzt-Linie,
/// Balken, Zeitspanne mit Restzeit und hellerer Füllung; die Ansage „läuft jetzt“ bleibt.
///
/// Der Sendername kommt **nicht** in die Zellenansage: Die Spur trägt ihn als Container-Label,
/// und eine Wiederholung in jeder Zelle zwänge VoiceOver, ihn je Sendung erneut zu lesen.
public struct EPGGridCellPresentation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Eine Sendung (laufend, vorbei oder kommend — siehe `state`).
        case programme
        /// Eine Lücke, die `now` enthält: „Keine Programminfo", startet den Sender.
        case gapContainingNow
        /// Die ganze Spur ohne jede Sendung: ruhige Leerspur, startet den Sender.
        case channelWithoutEPG
        /// Lücke in Vergangenheit oder Zukunft: stiller Füller ohne Aktion.
        case filler
    }

    /// Was Antippen/Auswählen bewirkt.
    public enum Activation: Sendable, Equatable {
        case startChannel
        case showInfo
        case none
    }

    /// Teile der VoiceOver-Ansage, in Lesereihenfolge. Die App setzt jeden in einen Text um.
    public enum SpeechPart: Sendable, Equatable {
        case title
        case timeRange
        /// Laufzustand als Wort („läuft jetzt" / „bereits gelaufen" / „kommt noch").
        case state(EPGGridLayout.ProgrammeState)
        case noProgrammeInfo
        case noProgrammeData
    }

    public let kind: Kind
    public let activation: Activation
    /// **Zweitaktion** (B-890, Gedrückthalten/Kontextmenü): `.showInfo` nur bei einer laufenden
    /// Sendung — deren Hauptaktion startet den Sender, die Beschreibung braucht deshalb einen
    /// zweiten Weg. Bei allen anderen Zellen `.none`: Vergangene und kommende Sendungen öffnen
    /// die Information ohnehin per Antippen.
    public var secondaryActivation: Activation {
        kind == .programme && state == .running ? .showInfo : .none
    }
    /// Rohtitel, nur bei `.programme`.
    public let title: String?
    /// Laufzustand einer Sendung; bei einer Lücke, die `now` enthält, `.running`; sonst `nil`.
    public let state: EPGGridLayout.ProgrammeState?
    /// Eine **laufende Sendung** (nicht die Lücke mit „jetzt“): Sie trägt Balken, Restzeit und den haftenden
    /// Titel. Ersetzt das frühere Flag der Marke „LÄUFT“; gleiche Bedingung, kein eigener Zustand.
    public var isRunning: Bool { kind == .programme && state == .running }
    /// Die **echten** Zeiten der Sendung (auch wenn die Zelle am Fensterrand abgeschnitten ist).
    public let timeRange: Range<Date>?
    /// Verbleibende volle Minuten, aufgerundet (mindestens 1), nur bei laufender Sendung.
    public let remainingMinutes: Int?
    /// Fortschritt `0...1`, nur bei laufender Sendung.
    public let progress: Double?
    /// Die Sendung beginnt vor bzw. endet nach dem Zellenbereich (Randabschnitt).
    public let isClippedAtStart: Bool
    public let isClippedAtEnd: Bool
    /// Zeigt die Zelle den Text „Keine Programminfo" (Lücke mit `now`)?
    public let showsNoProgrammeInfoLabel: Bool
    /// Zeigt sie den Text für eine Spur ohne Programmdaten?
    public let showsNoProgrammeDataLabel: Bool
    /// VoiceOver-Element? Stille Füller nicht.
    public let isAccessibilityElement: Bool
    /// tvOS: fokussierbar. Deckungsgleich mit `activation != .none`.
    public let isFocusable: Bool
    public let speechOrder: [SpeechPart]

    /// - Parameters:
    ///   - segment: das Segment der Spur.
    ///   - laneHasProgrammes: Enthält die Spur im Fenster überhaupt Sendungen? `false` macht die
    ///     einzige Lücke zur Leerspur eines Senders ohne EPG.
    ///   - now: der Zeitpunkt für Laufzustand, Restzeit und Fortschritt.
    public static func make(
        segment: EPGGridLayout.Segment, laneHasProgrammes: Bool, at now: Date
    ) -> EPGGridCellPresentation {
        switch segment {
        case .programme(let programme, let range):
            let state = EPGGridLayout.state(of: programme, at: now)
            let running = state == .running
            let remaining: Int? = running
                ? max(1, Int((programme.stop.timeIntervalSince(now) / 60).rounded(.up))) : nil
            let progress: Double? = running
                ? LiveProgrammeLayout.progress(
                    for: ProgrammeInfo(title: programme.title, start: programme.start, stop: programme.stop),
                    at: now
                ) : nil
            return EPGGridCellPresentation(
                kind: .programme,
                activation: running ? .startChannel : .showInfo,
                title: programme.title,
                state: state,
                timeRange: programme.start..<programme.stop,
                remainingMinutes: remaining,
                progress: progress,
                isClippedAtStart: programme.start < range.lowerBound,
                isClippedAtEnd: programme.stop > range.upperBound,
                showsNoProgrammeInfoLabel: false,
                showsNoProgrammeDataLabel: false,
                isAccessibilityElement: true,
                isFocusable: true,
                speechOrder: [.title, .timeRange, .state(state)]
            )
        case .gap(let range):
            if !laneHasProgrammes {
                // Ganze Spur ohne Sendungen: IMMER startbar (auch wenn `now` außerhalb des Fensters
                // liegt) — jede Spur braucht ein Ziel.
                return EPGGridCellPresentation(
                    kind: .channelWithoutEPG, activation: .startChannel, title: nil,
                    state: range.contains(now) ? .running : nil,
                    timeRange: nil, remainingMinutes: nil, progress: nil,
                    isClippedAtStart: false, isClippedAtEnd: false,
                    showsNoProgrammeInfoLabel: false, showsNoProgrammeDataLabel: true,
                    isAccessibilityElement: true, isFocusable: true,
                    speechOrder: [.noProgrammeData]
                )
            }
            guard range.contains(now) else { return filler }
            return EPGGridCellPresentation(
                kind: .gapContainingNow, activation: .startChannel, title: nil, state: .running,
                timeRange: nil, remainingMinutes: nil, progress: nil,
                isClippedAtStart: false, isClippedAtEnd: false,
                showsNoProgrammeInfoLabel: true, showsNoProgrammeDataLabel: false,
                isAccessibilityElement: true, isFocusable: true,
                speechOrder: [.noProgrammeInfo, .state(.running)]
            )
        }
    }

    private static let filler = EPGGridCellPresentation(
        kind: .filler, activation: .none, title: nil, state: nil,
        timeRange: nil, remainingMinutes: nil, progress: nil,
        isClippedAtStart: false, isClippedAtEnd: false,
        showsNoProgrammeInfoLabel: false, showsNoProgrammeDataLabel: false,
        isAccessibilityElement: false, isFocusable: false, speechOrder: []
    )
}
