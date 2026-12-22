import Foundation
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-753: aus `RailArtworkStore.swift` hierher verschoben (Datei-Laengen-Gate, Muster B-578) —
// **reine Verschiebung, Logik byte-identisch**. Der Anlass war die Ersatzkette: Sie liess die
// Ursprungsdatei ueber 400 Zeilen wachsen. Der Schnitt liegt an der Naht, die ohnehin da war —
// oben der Artwork-Speicher (Zustand, Nachladen), hier die reine Abbildung Kanal → Anzeigewert.

// MARK: - CatalogDisplayable → CatalogItem (Task 4, generisch seit B-410 Teil 2)

/// Baut den reinen Anzeige-Wert (`CatalogItem`, IPTVDesignSystem) aus einem Kanal-Cache-Eintrag —
/// pure Funktion (kein SwiftData-/Netz-Zugriff), damit Home/Grids sie identisch nutzen können.
/// Generisch über `CatalogDisplayable` (siehe dort) — `CachedChannel` UND `CachedChannelSnapshot`.
enum CatalogItemMapping {
    /// Feste Verlaufs-Palette (`DesignTokens.placeholderGradients`) — deterministisch
    /// per `streamID` gewählt, damit dieselbe Karte über Re-Renders hinweg denselben Verlauf
    /// zeigt (kein Flackern beim Scrollen/erneuten Query-Tick), solange kein echtes Artwork
    /// vorliegt.
    private static let gradients = DesignTokens.placeholderGradients

    /// Platzhalter-Fläche für Zeilen, die kein Bild haben (B-677, Downloads-Liste) — **dieselbe
    /// Palette und dieselbe Seed-Regel wie die Katalogkarten.** Ein Titel ohne Bild soll in beiden
    /// Listen gleich aussehen; eine zweite Palette daneben wäre genau die Sorte stiller
    /// Abweichung, die später niemand mehr zurückführen kann. Die Auswahl ist prozess-lokal
    /// stabil (`gradientIndex`, s. dort) — das genügt, weil sie nur die Anzeige betrifft.
    static func placeholderGradient(seed: String) -> LinearGradient {
        let pair = gradients[gradientIndex(seed: seed)]
        return LinearGradient(
            colors: [pair.top, pair.bottom], startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// Titel = Kanal-Name, Poster = Artwork-Cache-Treffer ?? Kanal-Logo (Design-Doc-Entscheidung
    /// 2), Untertitel = Gruppe ?? Quellenname. `id` ist nur ein render-stabiler Anzeige-Wert
    /// (`inProcessItemID`, s. dort) — die ECHTE Verknüpfung Karte→Kanal tragen die Aufrufer
    /// selbst neben dem Anzeige-Wert (z.B. `HomeScreen.HomeCard`),
    /// nie über diese ID.
    ///
    /// `providerPosterIsUnavailable` (B-753): Das Anbieter-Bild dieses Kanals hat sich als
    /// unerreichbar erwiesen, es faellt als Rueckfall aus. Ohne diesen Schalter bliebe die tote
    /// Adresse unter dem TMDB-Treffer liegen und die Karte versuchte sie bei jedem Erscheinen
    /// erneut. Default `false` — alle Aufrufstellen ausser dem Katalog-Raster bleiben unberuehrt.
    static func catalogItem<Channel: CatalogDisplayable>(
        for channel: Channel, sourceName: String, posterURL: String?, watchProgress: Double? = nil,
        backdropURL: String? = nil, providerPosterIsUnavailable: Bool = false
    ) -> CatalogItem {
        let kind: CatalogKind = switch channel.kind {
        case .series: .series
        case .live: .live
        case .vod: .film
        }
        let resolvedPosterURL = posterURL ?? (providerPosterIsUnavailable ? nil : channel.logoURL)
        return catalogItem(
            identitySeed: "\(channel.sourceID?.uuidString ?? "-")|\(channel.kind.rawValue)|\(channel.streamID)",
            gradientSeed: channel.streamID,
            title: displayedTitle(channel.name, kind: kind),
            kind: kind,
            genre: channel.groupTitle ?? sourceName,
            sourceName: sourceName,
            posterURL: resolvedPosterURL,
            posterIsArtwork: CatalogItem.posterIsArtworkForDisplay(
                resolvedPosterURL: resolvedPosterURL, kind: kind
            ),
            watchProgress: watchProgress,
            backdropURLString: backdropURL
        )
    }

    /// Episoden-Fassung (B-213): Weiterschauen-Karten für Serien-Episoden haben KEINEN
    /// `CachedChannel`-Eintrag (Episoden werden nicht gecacht) — der Titel-Snapshot am
    /// `WatchProgress` selbst liefert Titel/Identität hier direkt statt über `CatalogDisplayable`.
    /// `posterURL` kommt vom Aufrufer (`RailArtworkStore.posterURL(seriesTitle:)`, cache-only). `title` ist fertig
    /// bereinigt (`EpisodeDisplayTitle.continueCardTitle`); die Katalog-Bereinigung schnitte den Folgenteil ab.
    static func catalogItem(
        episodeStreamID: String, sourceID: UUID?, title: String, posterURL: String?, watchProgress: Double?
    ) -> CatalogItem {
        catalogItem(
            identitySeed: "\(sourceID?.uuidString ?? "-")|\(ChannelKind.series.rawValue)|\(episodeStreamID)",
            gradientSeed: episodeStreamID,
            title: title,
            kind: .series,
            genre: "",
            sourceName: nil,
            posterURL: posterURL,
            posterIsArtwork: CatalogItem.posterIsArtworkForDisplay(
                resolvedPosterURL: posterURL, kind: .series
            ),
            watchProgress: watchProgress
        )
    }

    /// Serien-Karte des M3U-Verzeichnisses (B-425): eine `CachedSeries`-Zeile statt eines
    /// Kanals — Identität über den Verzeichnis-Schlüssel, Artwork cache-only über den
    /// Serientitel (`RailArtworkStore.posterURL(seriesTitle:)`).
    ///
    /// **B-809:** Fehlt ein TMDB-Seriencover, darf das gespeicherte Anbieter-/Episodenbild
    /// (`series.logoURL`) als Ersatz dienen. Das ändert die frühere B-544-Sperre bewusst;
    /// TMDB behält Vorrang, sobald ein Treffer vorliegt.
    static func catalogItem(
        series: CachedSeriesSnapshot, sourceName: String, posterURL: String?,
        providerPosterIsUnavailable: Bool = false
    ) -> CatalogItem {
        let providerLogo = providerPosterIsUnavailable ? nil : series.logoURL
        let resolvedPosterURL = DisplayArtworkPriority.seriesCardPoster(
            tmdbPoster: posterURL, providerLogo: providerLogo
        )
        return catalogItem(
            identitySeed: series.id,
            gradientSeed: series.seriesKey,
            title: displayedTitle(series.displayTitle, kind: .series),
            kind: .series,
            genre: series.groupTitle ?? sourceName,
            sourceName: sourceName,
            posterURL: resolvedPosterURL,
            posterIsArtwork: CatalogItem.posterIsArtworkForDisplay(
                resolvedPosterURL: resolvedPosterURL, kind: .series
            ),
            watchProgress: nil
        )
    }

    /// Karte der Beliebtheits-Reihen (B-780 PR 3, Plan „Wo das schiefgehen kann" Nr. 12): der
    /// Listentitel bleibt VERBATIM, **ohne** `displayedTitle`/`TitleSanitizer` — der Anbieter-Sanitizer
    /// ist für Katalog-Rohnamen mit Tags gebaut und würde einen echten Titel beschneiden können.
    /// Das Plakat kommt direkt aus der Liste (Befund E des Plans) — deshalb hier kein `posterURL`-
    /// Parameter mit Fallback-Logik, nur der bereits fertige Wert aus `TrendingEntry.posterPath`
    /// (volle Anzeige-URL, bei TMDB über `TMDBClient` gebildet).
    static func catalogItem(trendingEntry entry: TrendingEntry, kind: CatalogKind, posterURL: String?) -> CatalogItem {
        catalogItem(
            identitySeed: "trending|\(kind.rawValue)|\(entry.id)",
            gradientSeed: String(entry.id),
            title: entry.title,
            kind: kind,
            genre: entry.year.map(String.init) ?? "",
            sourceName: nil,
            posterURL: posterURL,
            posterIsArtwork: CatalogItem.posterIsArtworkForDisplay(resolvedPosterURL: posterURL, kind: kind),
            watchProgress: nil
        )
    }

    /// B-716: Filme und Serien zeigen den kurzen Anzeigenamen — Sprach- und Regionaltags des
    /// Anbieters fallen, Qualität und Jahr bleiben stehen. Live bleibt vollständig roh:
    /// Sendernamen sind keine Werkstitel, und ein Kürzel darin gehört oft zum Sender selbst.
    private static func displayedTitle(_ raw: String, kind: CatalogKind) -> String {
        guard kind != .live else { return raw }
        return TitleSanitizer.displayTitle(raw)
    }

    private static func catalogItem(
        identitySeed: String, gradientSeed: String, title: String, kind: CatalogKind,
        genre: String, sourceName: String?, posterURL: String?, posterIsArtwork: Bool = false,
        watchProgress: Double?, backdropURLString: String? = nil
    ) -> CatalogItem {
        let gradient = gradients[gradientIndex(seed: gradientSeed)]
        return CatalogItem(
            id: inProcessItemID(seed: identitySeed),
            title: title,
            year: "",
            genre: genre,
            kind: kind,
            gradientTop: gradient.top,
            gradientBottom: gradient.bottom,
            watchProgress: watchProgress,
            channelName: sourceName,
            posterURLString: posterURL,
            posterIsArtwork: posterIsArtwork,
            backdropURLString: backdropURLString
        )
    }

    /// NUR prozess-lokal deterministisch (Swifts `Hasher` salzt pro Prozessstart) und NUR für
    /// die render-stabile `CatalogItem.id` gedacht — dieselbe Karte behält über Body-Neuaufbauten
    /// dieselbe Anzeige-Identität (kein Flackern). NIEMALS persistieren, syncen oder als
    /// Rück-Lookup verwenden (die Kanal-Verknüpfung tragen Aufrufer
    /// explizit neben dem Anzeige-Wert).
    private static func inProcessItemID(seed: String) -> UUID {
        var lowHasher = Hasher()
        lowHasher.combine(seed)
        lowHasher.combine(0)
        var highHasher = Hasher()
        highHasher.combine(seed)
        highHasher.combine(1)
        let low = UInt64(bitPattern: Int64(lowHasher.finalize())).bigEndianBytes
        let high = UInt64(bitPattern: Int64(highHasher.finalize())).bigEndianBytes
        return UUID(uuid: (
            low[0], low[1], low[2], low[3], low[4], low[5], low[6], low[7],
            high[0], high[1], high[2], high[3], high[4], high[5], high[6], high[7]
        ))
    }

    private static func gradientIndex(seed: String) -> Int {
        abs(seed.hashValue) % gradients.count
    }
}

private extension UInt64 {
    /// Big-Endian-Bytes für den `inProcessItemID(for:)`-Bau — kein Sicherheitszweck, nur eine
    /// stabile Aufteilung des Hash-Werts auf UUID-Bytes.
    var bigEndianBytes: [UInt8] {
        let value = bigEndian
        return withUnsafeBytes(of: value) { Array($0) }
    }
}

extension CatalogItem {
    /// Persönliche Listen („Weiterschauen“, Favoriten) zeigen nur den Namen: ohne Jahr, Qualität und
    /// Anbieter-Zusätze (B-996, `TitleSanitizer.shortTitle`). Live behält den Sendernamen. Aus dem
    /// **Rohnamen**, nicht aus `title`: Der ist schon für den Katalog bereinigt.
    func withShortTitle(from rawName: String) -> CatalogItem {
        kind == .live ? self : withTitle(TitleSanitizer.shortTitle(rawName))
    }
}
