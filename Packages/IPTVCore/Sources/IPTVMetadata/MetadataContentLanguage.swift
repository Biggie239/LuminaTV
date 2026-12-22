import Foundation

/// Die Inhaltsprache für die Metadaten folgt bewusst einer kleinen, eindeutigen Produktregel:
/// deutsche Systeme erhalten deutsche Metadaten, alle übrigen englische. Die aktuelle Sprache
/// richtet sich nach der tatsächlich vom App-Bundle gewählten Lokalisierung, damit UI und Metadaten
/// auch bei mehreren bevorzugten Sprachen oder einer App-spezifischen Systemwahl übereinstimmen.
public enum MetadataContentLanguage: String, Sendable, CaseIterable {
    case german = "de-DE"
    case english = "en-US"

    /// Sprachcode ohne Region, wie TMDB ihn in `original_language` führt.
    var languageCode: String {
        switch self {
        case .german: "de"
        case .english: "en"
        }
    }

    public static var current: Self {
        preferred(
            resolvedLocalization: Bundle.main.preferredLocalizations.first,
            fallbackSystemLocale: .autoupdatingCurrent
        )
    }

    public static func preferred(for locale: Locale) -> Self {
        locale.language.languageCode?.identifier.lowercased() == "de" ? .german : .english
    }

    static func preferred(resolvedLocalization: String?, fallbackSystemLocale: Locale) -> Self {
        guard let resolvedLocalization else { return preferred(for: fallbackSystemLocale) }
        return preferred(for: Locale(identifier: resolvedLocalization))
    }

}
