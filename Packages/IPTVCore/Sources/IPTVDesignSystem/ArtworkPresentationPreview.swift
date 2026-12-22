import Foundation

/// **Nur DEBUG: Sichtprüfung der Darstellungen „Plakat" und „Szenenbild" per Startargument** (B-882
/// PR 2, Muster `UITestStoreFixture`, B-871).
///
/// Startargument `-ArtworkPresentationPreview <wert>` mit `<wert>` = `on` (nur den Schalter für
/// diese Sitzung als „an" behandeln, Wahl bleibt die gespeicherte), `poster` oder `backdrop`
/// (zusätzlich den Stil für diese Sitzung erzwingen). Jeder andere oder fehlende Wert tut nichts.
///
/// Gelesen wird **ausschließlich** `ProcessInfo.processInfo.arguments`, nie `UserDefaults` — dort
/// läge auch ein gespeicherter Wert gleichen Namens. Es wird nichts
/// gespeichert: Die Wahl des Nutzers bleibt unberührt, nach dem Neustart ohne Argument gilt wieder
/// der Schalter `ArtworkPresentation.isOfferedInThisBuild`.
///
/// Der gesamte Block steht nicht im Release-Build: kein Argument-String, kein Code.
public enum ArtworkPresentationPreview {
    /// Was das Argument verlangt: den Schalter (`style == nil`) oder zusätzlich einen Stil.
    public struct Request: Equatable, Sendable {
        public let style: ArtworkPresentationStyle?

        public init(style: ArtworkPresentationStyle?) {
            self.style = style
        }
    }

    /// Die Anfrage dieser Sitzung; im Release-Build immer `nil`.
    public static var sessionRequest: Request? {
        #if DEBUG
        debugSessionRequest
        #else
        nil
        #endif
    }

    #if DEBUG
    public static let argument = "-ArtworkPresentationPreview"

    private static let debugSessionRequest = request(in: ProcessInfo.processInfo.arguments)

    /// Streng validiert: nur `on`, `poster`, `backdrop` — genau so geschrieben, direkt hinter dem
    /// Argument. Alles andere (Tippfehler, Großschreibung, fehlender Wert) tut nichts.
    public static func request(in arguments: [String]) -> Request? {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "on": return Request(style: nil)
        case ArtworkPresentationStyle.poster.rawValue: return Request(style: .poster)
        case ArtworkPresentationStyle.backdrop.rawValue: return Request(style: .backdrop)
        default: return nil
        }
    }
    #endif
}
