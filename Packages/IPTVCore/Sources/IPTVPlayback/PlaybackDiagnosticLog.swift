import Foundation

/// **Das VLC-Diagnoseprotokoll als reine Regeln** (B-819): wann es läuft und was es schreiben darf.
///
/// Die App protokolliert sonst nur Zustandswechsel des Players. Bleibt das Bild stehen, während
/// VLC weiter „spielt" meldet, steht dort nichts. Für eine Gerätediagnose lässt sich deshalb
/// mitschreiben, **welcher Teil von VLC wann wie schwer etwas gemeldet hat** — nur, wenn der
/// Prozess mit der Umgebungsvariable `LUMINA_VLC_DIAGNOSE` gestartet wurde.
///
/// **Vom Meldungstext wird nichts geschrieben — kein Wort, keine Zahl, keine Länge**
/// (Nutzerentscheid 2026-10-10). VLC nennt in seinen Meldungen die Adresse des Streams,
/// und bei Xtream stehen Benutzername und Passwort im Pfad. Zwei Anläufe, den Text zu
/// entschärfen, scheiterten an derselben Frage: Ein freigegebenes Wort oder eine freigegebene
/// Zahl kann selbst der Zugang sein. Ohne Text stellt sich die Frage nicht.
public enum PlaybackDiagnosticLog {
    /// Die Stufen entsprechen `VLCLogLevel` (0 = nur Fehler … 3 = alles).
    public enum Level: Int, Sendable, Equatable {
        case error = 0
        case warning
        case info
        case debug
    }

    public static let environmentKey = "LUMINA_VLC_DIAGNOSE"
    public static let unknownModule = "-"
    static let maximumModuleLength = 32

    /// `nil` heißt: kein Diagnoseprotokoll. Das gilt für jede fehlende, leere oder unbekannte
    /// Angabe — ein Tippfehler schaltet nichts ein.
    public static func level(environment: [String: String]) -> Level? {
        switch environment[environmentKey]?.lowercased() {
        case "error": .error
        case "warning": .warning
        case "info": .info
        case "debug": .debug
        default: nil
        }
    }

    /// Der Modulname aus VLCs Kontext, sofern er wie der Name eines Quellmoduls aussieht
    /// (`es_out`, `mkv`, `http`): ASCII-Kleinbuchstaben, Ziffern und Unterstrich. Alles andere —
    /// auch Großschreibung, Punkte, Leerraum — wird zu `unknownModule`. VLC füllt das Feld aus
    /// dem Namen der Quelldatei, nicht aus dem Stream; die Formprüfung hält daran fest.
    public static func moduleLabel(_ module: String?) -> String {
        guard let module, !module.isEmpty, module.utf8.count <= maximumModuleLength,
              module.utf8.allSatisfy(isModuleByte) else { return unknownModule }
        return module
    }

    private static func isModuleByte(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || byte == UInt8(ascii: "_")
    }
}
