import Foundation

/// Gemeinsame Bildpriorität für Katalog, Start-Bühne und Detail-Hero (B-809).
///
/// Eine Regel an einer Stelle, damit Serienkarten, Hero und Detailseiten nicht
/// auseinanderlaufen. Bewusst rein und ohne Netz- oder Cache-Zugriff — die Aufrufer
/// liefern bereits aufgelöste Adressen bzw. den Unavailable-Check.
public enum DisplayArtworkPriority {
    /// Brauchbare Bildadresse oder `nil`. Leer und nur Whitespace zählen nicht.
    public static func usable(_ url: String?) -> String? {
        guard let url else { return nil }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Serienkarte und verwandte Cover-Flächen: TMDB-Seriencover vor Anbieter-/Episodenbild.
    ///
    /// Ändert bewusst die frühere B-544-Sperre: Fehlt ein TMDB-Cover, darf das gespeicherte
    /// Folgenbild der ersten Episode als Ersatz dienen. Bei anderen Quellen kann damit auch ein
    /// Episoden-Still als Cover erscheinen — das ist der freigegebene Preis des kleinen Umfangs.
    public static func seriesCardPoster(tmdbPoster: String?, providerLogo: String?) -> String? {
        usable(tmdbPoster) ?? usable(providerLogo)
    }

    /// Breitbild-Flächen (Start-Bühne, Film-/Serien-Detail): echtes Backdrop vor Anbieter-/Posterbild.
    ///
    /// Hochkantposter werden in der bestehenden Fläche beschnitten; es entsteht kein neues
    /// Panorama. Fehlen beide Adressen, bleibt die typografische Ersatzdarstellung beim Aufrufer.
    public static func wideStageImage(backdrop: String?, providerOrPoster: String?) -> String? {
        usable(backdrop) ?? usable(providerOrPoster)
    }

    /// Wie `wideStageImage`, aber tote Adressen fallen vorher aus (B-753). Seit dem B-889-Rückfall
    /// gilt das auch für das Szenenbild: Antwortet dessen Server nicht, rückt das Anbieter-/Plakatbild nach.
    ///
    /// Karten und Detail-Heroes müssen dieselbe wirksame Provider-URL verwenden — sonst lädt das
    /// Detail erneut eine URL, die die Karte bereits als unerreichbar kennt.
    public static func wideStageImage(
        backdrop: String?,
        providerOrPoster: String?,
        isUnavailable: (String) -> Bool
    ) -> String? {
        let scene = usable(backdrop).flatMap { isUnavailable($0) ? nil : $0 }
        let provider = usable(providerOrPoster).flatMap { isUnavailable($0) ? nil : $0 }
        return wideStageImage(backdrop: scene, providerOrPoster: provider)
    }

    /// B-889: Szenenbild für Breitbild-Flächen. Ist die Anreicherung (TMDB) an, gewinnt deren Querbild und das
    /// Anbieter-Querbild füllt die Lücke; ist es aus, zählt nur das Anbieterbild — ein
    /// Anreicherungsbild wird dann nie gezeigt.
    public static func sceneBackdrop(
        enrichmentEnabled: Bool,
        enrichmentBackdrop: String?,
        providerBackdrop: String?
    ) -> String? {
        enrichmentEnabled ? usable(enrichmentBackdrop) ?? usable(providerBackdrop) : usable(providerBackdrop)
    }
}
