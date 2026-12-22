import Foundation
import IPTVParsing

/// Die Diagnose eines gescheiterten Abrufs: ein festes Wort, die **Art** des Fehlers und eine
/// Nummer — nie die Adresse, nie `localizedDescription`, nie ein `userInfo` (Plan §8 Nr. 5,
/// ADR 0002). Ein `URLError` trägt die Adresse in genau diesen Feldern.
struct EPGFailureDiagnosis: Sendable, Equatable {
    let word: EPGProgrammeFailureWord
    /// Der Typname des Fehlers (`URLError`, `UnpackError`, …) — nur der Typ, kein Inhalt.
    let errorType: String
    /// URL-Fehlercode, HTTP-Status oder der Code des Fehlers; `nil`, wenn es keinen gibt.
    let code: Int?

    /// Eine Protokollzeile aus festen Wörtern und Zahlen.
    var logLine: String {
        "word=\(word.rawValue) type=\(errorType) code=\(code.map(String.init) ?? "-")"
    }

    /// **Reine Funktion Fehler → Diagnose.** `nil` für einen Abbruch der Task: Er ist kein Fehler
    /// des Abrufs und setzt kein Wort. Fehler ohne eigenes Wort bekommen `fallback`, das Wort der
    /// Stufe, in der sie auftraten.
    static func diagnose(_ error: Error, fallback: EPGProgrammeFailureWord) -> EPGFailureDiagnosis? {
        if error is CancellationError { return nil }
        let type = String(describing: Swift.type(of: error))
        switch error {
        case let download as EPGExternalDownloadError:
            return diagnose(download, type: type)
        case let urlError as URLError:
            if urlError.code == .cancelled { return nil }
            // Fester Name: Ein `URLError` kann als `NSError` ankommen, und der Typname soll nicht vom
            // Weg abhängen, auf dem er ankam.
            return EPGFailureDiagnosis(word: .download, errorType: "URLError", code: urlError.code.rawValue)
        case let unpack as EPGFeedUnpacker.UnpackError:
            let word: EPGProgrammeFailureWord = unpack == .outputLimitExceeded ? .tooLarge : .unpack
            return EPGFailureDiagnosis(word: word, errorType: type, code: nil)
        case XMLTVParseError.malformed:
            return EPGFailureDiagnosis(word: .notXMLTV, errorType: type, code: nil)
        default:
            return EPGFailureDiagnosis(word: fallback, errorType: type, code: (error as NSError).code)
        }
    }

    private static func diagnose(_ error: EPGExternalDownloadError, type: String) -> EPGFailureDiagnosis {
        switch error {
        case .http(let status):
            // Die Gegenstelle lehnt ab oder drosselt: eigenes Wort, damit die Liste es von einem
            // Netzfehler trennt.
            let blocked: Set<Int> = [401, 403, 429, 451]
            return EPGFailureDiagnosis(word: blocked.contains(status) ? .blocked : .download, errorType: type, code: status)
        case .tooLarge:
            return EPGFailureDiagnosis(word: .tooLarge, errorType: type, code: nil)
        case .insecureRedirect:
            return EPGFailureDiagnosis(word: .insecureRedirect, errorType: type, code: nil)
        case .tooManyRedirects:
            return EPGFailureDiagnosis(word: .insecureRedirect, errorType: type, code: EPGRedirectPolicy.maxHops)
        case .transport(let code):
            return EPGFailureDiagnosis(word: .download, errorType: type, code: code)
        }
    }
}
