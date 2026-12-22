import Foundation

/// **Was die Quelle über ihre Programmdaten weiß** (B-898 R8a-2; Plan 6.2, Fassung 2 F3).
///
/// Vier Zustände statt eines `Bool?`, weil „Abfrage fehlgeschlagen" etwas anderes heißt als „nachweislich kein
/// Programm": Nach einem Lesefehler **lädt** der Jetzt/Gleich-Speicher der Liste weiter und kann Programm liefern.
/// Wer den Fehler wie „kein Programm" behandelt, reserviert zu wenig Höhe, und die Zeilen springen, sobald Daten kommen.
public enum SourceProgrammeSignal: Equatable, Sendable {
    /// Noch nicht gelesen.
    case unknown
    /// Die Quelle hat sichtbare Programmdaten.
    case available
    /// Die Abfrage lief durch und fand **nachweislich kein** Programm.
    case absent
    /// Die Abfrage ist fehlgeschlagen — über die Daten ist nichts bekannt.
    case unreadable

    /// Das Ergebnis der Quellabfrage. Jeder Fehler ist `.unreadable`, nie `.absent`.
    public init(readResult: Result<Bool, any Error>) {
        switch readResult {
        case .success(true): self = .available
        case .success(false): self = .absent
        case .failure: self = .unreadable
        }
    }

    /// Der gröbere Wert für das Raster und den Umschalter („im Zweifel kein Raster"): nur `.available`
    /// bietet das Raster an. `nil` = noch nicht gelesen.
    public var hasProgrammes: Bool? {
        switch self {
        case .unknown: nil
        case .available: true
        case .absent, .unreadable: false
        }
    }
}

/// **Der Layoutmodus einer Senderliste — die eine Quelle der Zeilenhöhe** (B-898 R8a-2, N7).
///
/// Die Höhe einer Zeile steht fest, **bevor** Programmdaten eintreffen können, und ändert sich durch eintreffende
/// Daten nicht. Dafür folgt der Modus derselben Bedingung, nach der der Jetzt/Gleich-Speicher der Liste läuft:
/// - `.programmeBlock`: Der Speicher lädt (Liste mit Programm, Quelle mit Programm, unbekannt oder nicht lesbar). Jede
///   Zeile reserviert den vollen Programmblock — auch ohne Programm.
/// - `.compact`: Es kommt nachweislich kein Programm („EPG aus", Quelle ohne Programmdaten). Die Zeile reserviert nur
///   die Hauptzeile und **zeichnet kein Programm**, auch wenn doch Daten eintreffen (etwa durch einen Import mitten im
///   Betrachten): Sie fällt nie auf eine natürliche Höhe zurück. Der Wechsel in `.programmeBlock` geschieht erst, wenn
///   das Quellsignal neu gelesen ist — und das liest die Ansicht vor dem Neuaufbau ihrer Zeilen.
///
/// Die Wahl liegt an der **Liste**, nicht an der Zeile: Alle Zeilen einer Liste haben denselben Modus. (Film- und
/// Serienzeilen sind unabhängig davon immer kompakt; das entscheidet die Inhaltsart an der Zeile.)
public enum ChannelRowLayoutMode: Equatable, Sendable {
    case programmeBlock
    case compact

    /// - Parameters:
    ///   - showsProgramme: Zeigt und lädt die Liste Programm? `false` bei „EPG aus" (der Speicher ist dort aus).
    ///   - signal: Das Quellsignal. Nur `.absent` spart die Höhe; jede Unsicherheit reserviert sie.
    public static func resolve(showsProgramme: Bool, signal: SourceProgrammeSignal) -> ChannelRowLayoutMode {
        guard showsProgramme else { return .compact }
        return signal == .absent ? .compact : .programmeBlock
    }
}
