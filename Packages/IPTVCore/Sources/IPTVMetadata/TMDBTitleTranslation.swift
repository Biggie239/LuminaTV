import Foundation

/// **Hat TMDB den Titel in der Inhaltssprache?** (B-975)
///
/// Fehlt eine Übersetzung, liefert TMDB im Titelfeld stillschweigend den Originaltitel — bei einem
/// französischen Film also den französischen. Erkennbar ist das nur zusammen mit der Originalsprache:
/// „Das Boot“ gleicht auf Deutsch seinem Originaltitel zu Recht.
enum TMDBTitleTranslation {
    /// Der Titel, wenn er in der Inhaltssprache belegt ist; `nil` beim bloßen Rückfall auf den Originaltitel.
    /// Gleicht er dem Original und fehlt die Originalsprache (alte Wochenliste), ist er ebenfalls unbelegt.
    static func translated(
        title: String?, original: String?, originalLanguage: String?, contentLanguage: MetadataContentLanguage
    ) -> String? {
        guard let title, title == original else { return title }
        return originalLanguage?.lowercased() == contentLanguage.languageCode ? title : nil
    }
}

extension TMDBSearchHit {
    func translatedTitle(_ language: MetadataContentLanguage) -> String? {
        TMDBTitleTranslation.translated(
            title: title, original: originalTitle, originalLanguage: originalLanguage, contentLanguage: language
        )
    }
}
