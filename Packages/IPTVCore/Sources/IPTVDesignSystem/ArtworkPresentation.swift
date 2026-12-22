import Foundation

/// **Darstellung der Bühnen- und Detail-Bilder: „Plakat" oder „Szenenbild"** (B-882).
///
/// `.poster` bringt die Bühne „Plakat pur" und die Detailseite „Programmheft"; `.backdrop`
/// („Szenenbild") ist die bisherige Darstellung und bleibt unverändert.
public enum ArtworkPresentationStyle: String, CaseIterable, Sendable {
    case poster
    case backdrop
}

/// Die gerätelokale Wahl der Darstellung (B-882, Nutzerentscheid 2026-11-12/13).
///
/// Gespeichert in `UserDefaults` — gerätelokal, nicht über CloudKit. Views lesen den Rohwert per
/// `@AppStorage(ArtworkPresentation.key)` und lösen ihn über `choice(raw:context:)` und
/// `style(raw:context:)` auf (`ArtworkPresentationContext.swift`) — die eine Auswertung für Start und Detail.
///
/// **Schlüsselname:** bewusst neu. Er steht nicht in `LegacyTMDBKeychain.legacyDefaultsKeys`
/// (`IPTVMetadata`), sonst löschte `removeLegacyDefaults` die Wahl bei jedem Start. Das Modul
/// kann `IPTVMetadata` nicht importieren; `ArtworkPresentationTests` nagelt den Wert fest, und
/// `SourceScopedDefaultsReset.preservedKeys` (`IPTVSync`) trägt dieselbe Zeichenkette.
public enum ArtworkPresentation {
    /// Startseiten-Bühne (Nutzerentscheid 2026-11-14: Startseite und Detailseite getrennt wählbar).
    /// Der Name stammt aus der Zeit mit einer gemeinsamen Wahl und bleibt, damit eine schon
    /// getroffene Wahl (TestFlight-Build 28) für die Startseite weiter gilt.
    public static let key = "artworkPresentationStyle"
    /// Film- und Serien-Detailseiten. Ohne eigene Wahl gilt dieselbe Regel wie für die Startseite.
    public static let detailKey = "artworkPresentationDetailStyle"

    /// Wo die Darstellung wirkt; jede Fläche hat ihren eigenen Schlüssel.
    public enum Area: CaseIterable, Sendable {
        case stage, detail

        public var key: String {
            switch self {
            case .stage: ArtworkPresentation.key
            case .detail: ArtworkPresentation.detailKey
            }
        }
    }

    /// Freigabeschalter: Bei `false` wirkt immer `.backdrop` und der Wähler
    /// bleibt verborgen. Seit B-882 PR 6 an — die Darstellung „Plakat" ist ausgeliefert.
    public static let isOfferedInThisBuild = true

    /// Der Freigabeschalter **dieser Sitzung**: der Build-Schalter, in DEBUG-Builds zusätzlich das
    /// Startargument `-ArtworkPresentationPreview` (nur Sichtprüfung, nie gespeichert). Wähler und
    /// Auswertung fragen hier, nicht die Konstante.
    public static var isOffered: Bool {
        isOfferedInThisBuild || ArtworkPresentationPreview.sessionRequest != nil
    }
}
