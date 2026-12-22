import SwiftUI

public enum CatalogKind: String, Sendable, Hashable {
    case film = "Film"
    case series = "Serie"
    case live = "Live"
}

public struct CatalogItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public private(set) var title: String
    public let year: String
    public let genre: String
    public let kind: CatalogKind
    public let gradientTop: Color
    public let gradientBottom: Color
    public var watchProgress: Double?
    public var channelName: String?
    public var airTime: String?
    /// Echtes Artwork (Design-Finish, Task 4): Poster-/Logo-URL aus dem TMDB-Cache
    /// (`TitleEnrichmentStore.cached(_:)`) oder Kanal-Logo-Fallback — `nil` lässt Karte/Hero
    /// wie bisher beim reinen Farbverlauf (Mock-Daten setzen dieses Feld nie, siehe `CatalogData`).
    public var posterURLString: String?
    /// Ist ein Bild sichtbar (true) und kein Live-Sender-Logo (B-484)? Nötig für den textlosen
    /// Poster-Look: `posterURLString` fällt in `CatalogItemMapping` auf das Kanal-/Provider-Poster
    /// zurück — Provider-Poster zählen ebenfalls als Artwork. Ausnahmen: Live-Logos (Name bleibt)
    /// und Karten ohne Bild (Farbverlauf-Fallback). Siehe `posterIsArtworkForDisplay`.
    public var posterIsArtwork: Bool
    /// Szenenbild im Breitformat (TMDB `backdrop_path`, `w1280`) — nur für die Hero-Bühne.
    /// Karten und Rails bleiben beim Plakat: Ein 16:9-Bild in einer 2:3-Karte wäre derselbe
    /// Formatfehler in der anderen Richtung.
    public var backdropURLString: String?
    /// B-889-Rückfall: das Querbild des Anbieters als eigener Ersatzkandidat der Bühne. Fällt das
    /// gewählte Szenenbild (`backdropURLString`, etwa von TMDB) aus, rückt es vor dem Plakat nach.
    public var providerBackdropURLString: String?

    public init(
        id: UUID = UUID(),
        title: String,
        year: String,
        genre: String,
        kind: CatalogKind,
        gradientTop: Color,
        gradientBottom: Color,
        watchProgress: Double? = nil,
        channelName: String? = nil,
        airTime: String? = nil,
        posterURLString: String? = nil,
        posterIsArtwork: Bool = false,
        backdropURLString: String? = nil,
        providerBackdropURLString: String? = nil
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.genre = genre
        self.kind = kind
        self.gradientTop = gradientTop
        self.gradientBottom = gradientBottom
        self.watchProgress = watchProgress
        self.channelName = channelName
        self.airTime = airTime
        self.posterURLString = posterURLString
        self.posterIsArtwork = posterIsArtwork
        self.backdropURLString = backdropURLString
        self.providerBackdropURLString = providerBackdropURLString
    }

    public var gradient: LinearGradient {
        LinearGradient(
            colors: [gradientTop, gradientBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Kopie mit gesetztem TMDB-Poster (B-481: gezielter Poster-Refresh der Home-Reihen). Nur
    /// `posterURLString`/`posterIsArtwork` ändern sich; Titel, Fortschritt, Verlauf u.a. bleiben
    /// unverändert — deshalb ist der gezielte Refresh verhaltensgleich zum vollen Snapshot-Neuaufbau.
    public func withPoster(_ urlString: String) -> CatalogItem {
        var copy = self
        copy.posterURLString = urlString
        copy.posterIsArtwork = true
        return copy
    }

    /// Kopie mit anderem Anzeigetitel (B-975): die Bühne zeigt denselben Titel wie die Detailseite.
    public func withTitle(_ title: String) -> CatalogItem {
        var copy = self
        copy.title = title
        return copy
    }

    /// Schwester zu `withPoster` (B-481-Muster): mutiert NUR das Szenenbild-Feld, damit der
    /// gezielte Refresh eine Karte adressieren kann, ohne den Rest neu zu bauen.
    public func withBackdrop(_ urlString: String) -> CatalogItem {
        var copy = self
        copy.backdropURLString = urlString
        return copy
    }

    /// B-889-Rückfall: mutiert NUR den Ersatzkandidaten `providerBackdropURLString`.
    public func withProviderBackdrop(_ urlString: String) -> CatalogItem {
        var copy = self
        copy.providerBackdropURLString = urlString
        return copy
    }

    /// Bild der Hero-Bühne (B-809): echtes Backdrop zuerst, sonst das vorhandene Plakat/
    /// Anbieterbild. Hochkantbilder werden in der Breitfläche beschnitten — freigegebener
    /// Kompromiss gegenüber der früheren Regel „nur Backdrop“ (B-491a). Fehlen beide, bleibt
    /// die typografische Ersatzdarstellung beim Aufrufer.
    public var heroImageURLString: String? {
        DisplayArtworkPriority.wideStageImage(
            backdrop: backdropURLString, providerOrPoster: posterURLString
        )
    }

    /// Wie `heroImageURLString`, aber als tot gemeldete Adressen fallen vorher aus (B-889-Rückfall):
    /// Antwortet der Szenenbild-Server nicht, rückt erst das Anbieter-Querbild nach, dann das Plakat;
    /// sind alle tot, bleibt `nil`.
    public func heroImageURLString(isUnavailable: (String) -> Bool) -> String? {
        let scene = [backdropURLString, providerBackdropURLString]
            .lazy
            .compactMap { DisplayArtworkPriority.usable($0) }
            .first { !isUnavailable($0) }
        return DisplayArtworkPriority.wideStageImage(
            backdrop: scene, providerOrPoster: posterURLString, isUnavailable: isUnavailable
        )
    }

    public var synopsis: String {
        switch title {
        case "Dune: Teil Zwei":
            "Paul Atreides verbündet sich mit den Fremen und zieht in den Krieg gegen jene, die seine Familie zerstörten – während eine Vision die Zukunft des Universums bedroht."
        case "Severance":
            "Mark leitet ein Team, dessen Erinnerungen zwischen Arbeit und Privatleben chirurgisch getrennt wurden. Doch ein Zwischenfall lässt beide Welten kollidieren."
        default:
            "Eine herausragende \(genre)-Produktion – exklusiv kuratiert für LuminaTV. In 4K Dolby Vision und Dolby Atmos."
        }
    }

    public var detailMeta: String {
        switch kind {
        case .film:
            "\(kind.rawValue)  ·  \(genre)  ·  \(year)  ·  FSK 12  ·  2 Std 46 Min"
        case .series:
            "\(kind.rawValue)  ·  \(genre)  ·  \(year)  ·  2 Staffeln  ·  FSK 12"
        case .live:
            "Live-TV  ·  \(channelName ?? "Live")  ·  Jetzt live"
        }
    }

    public var detailChips: [String] {
        switch kind {
        case .film:
            [year, genre, "FSK 12", "4K Dolby Vision", "Deutsch / OV"]
        case .series:
            [year, genre, "2 Staffeln", "4K Dolby Vision", "Deutsch / OV"]
        case .live:
            [year, genre, "Live", "HD", "Deutsch"]
        }
    }

    /// Entscheidet, ob der Titel-Overlay auf einem gerenderten Bild entfällt (B-484).
    public static func posterIsArtworkForDisplay(resolvedPosterURL: String?, kind: CatalogKind) -> Bool {
        guard resolvedPosterURL != nil else { return false }
        if kind == .live { return false }
        return true
    }
}
