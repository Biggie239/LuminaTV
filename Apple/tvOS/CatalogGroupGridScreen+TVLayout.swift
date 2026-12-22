import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// tvOS-Aufbau des Filme-/Serien-Poster-Grids (B-533 ②, Task 3, Handoff-Design 7c/8f) —
/// `CatalogGroupGridScreen.card`/`.safeAreaInset` verzweigen per `#if os(tvOS)` hierher. iOS/
/// iPadOS bleiben bei `ContentPosterCard` byte-identisch (Produktentscheid-
/// Dokument, Punkt „reine View-Ebene").
///
/// Lade-/Sortier-/Favoriten-Logik läuft über die BESTEHENDEN Bindings aus
/// `CatalogGroupGridScreen.swift` (`select(_:)`, `favoriteToggleButton(for:isFavorite:)`,
/// `catalogItem(for:)`, `sortMenu`, `sort`) — diese Datei fügt nur die Fokus-Poster-Karte
/// (`TVFocusPosterCard`) und den Header (`TVPosterGridChrome`) hinzu. Der B-524-Ladepfad selbst
/// (`loadInitial`/`loadMore`, `loadedCompletionCount`) bleibt UNVERÄNDERT (kein einziges Zeichen
/// in diesen beiden Funktionen angefasst) — Task 4 (A–Z-Sprungleiste, unten) verdrahtet stattdessen
/// einen ZUSÄTZLICHEN Pfad daneben (`jump(to:)`/`loadPrevious()`), der das bestehende, ebenfalls
/// unveränderte `fetchPage` WIEDERVERWENDET statt es zu duplizieren.
extension CatalogGroupGridScreen {
    // MARK: - Kopfzeile

    var tvHeader: some View {
        TVPosterGridChrome(
            context: tvContextLabel,
            title: navigationTitleText,
            countText: tvCountText,
            reservesJumpRail: true,
            // B-578: eigener Knopf statt des `Menu` — Begründung in `TVSortCircleButton`.
            // B-640: Dieselbe Offenlegung wie in der iOS-Fassung — nur Xtream liefert ein Datum.
            sortMenu: {
                TVSortCircleButton(current: sort) {
                    sortRaw = $0.rawValue
                }
            }
        )
    }

    private var tvContextLabel: LocalizedStringKey {
        kind == .series ? "Serien" : "Filme"
    }

    /// „<Zähler> Titel · <Sortierung>" — `nil` (ganze Zeile entfällt), wenn der Aufrufer keinen
    /// Gesamtzähler kennt (`channelCount`, s. Typ-Doku `CatalogGroupGridScreen`). String-
    /// Interpolation statt `Text` + `Text` (seit tvOS 26 deprecated).
    private var tvCountText: Text? {
        guard let channelCount else { return nil }
        return Text("\(String(CountedText.titles(channelCount))) · \(Text(Self.sortLabel(sort)))")
    }

    // MARK: - Karte

    /// Fokus-Meta aus dem lokalen Anreicherungs-Cache. Die Serien-Staffelzahl ist für diesen
    /// Xtream-Katalogpfad nicht vorhanden; die M3U-Verzeichnis-Karte ergänzt sie separat.
    private func tvMetaLine(year: Int?, rating: String?) -> String? {
        var parts: [String] = []
        if kind == .vod, let year {
            parts.append(String(year))
        }
        if let rating {
            parts.append("★ \(rating)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    func tvCard(for channel: CachedChannelSnapshot, size: CGSize, favorite: GridCardFavorite) -> some View {
        let item = catalogItem(for: channel)
        // B-972: **eine** Wertung für Abzeichen, Fokuszeile und Ansage.
        let rating = cardFaces[channel.id]?.rating
        let metadataRequest = TVFocusPosterMetadataStore.Request.catalog(channel: channel, kind: kind)
        let metadata = metadataRequest.flatMap { focusPosterMetadataStore?.metadata(for: $0) }
        TVFocusPosterCard(
            item: item, width: size.width, height: size.height,
            isFavorite: favorite.star, metaLine: tvMetaLine(year: metadata?.year, rating: rating),
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: channel.newBadgeDate),
            // B-783: identisch zur iOS-Karte (`CatalogGroupGridScreen.card`).
            ratingText: rating,
            onSelect: { select(channel) },
            // B-753: identisch zur iOS-Karte (`CatalogGroupGridScreen.card`).
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: channel) }
        )
        // B-428: derselbe Langdruck-Toggle wie auf der iOS-Karte (`CatalogGroupGridScreen.card`).
        .contextMenu {
            favoriteToggleButton(for: channel, favorite: favorite)
        }
        // Dasselbe On-Demand-Artwork-Laden wie die iOS-Karte (Muster `CatalogGroupGridScreen.card`),
        // inklusive der B-753-Identitaet — s. `CardFaceHolds.loadIdentity(for:store:)`.
        .task(id: cardFaces.loadIdentity(for: channel, store: artworkStore)) {
            guard let artworkStore else { return }
            await cardFaces.load(channel, store: artworkStore)
        }
        // B-902 PR 4a: Die Kennung enthält, ob der Kartenwert schon da ist — trifft der
        // TMDB-Treffer nach dem ersten Lesen ein, liest die Fokuszeile neu, ohne Scrollen.
        .task(id: TVFocusMetadataTaskID(
            store: focusPosterMetadataStore.map(ObjectIdentifier.init),
            hasCardValue: artworkStore?.hasCardValue(for: channel) ?? false
        )) {
            guard let metadataRequest, let focusPosterMetadataStore else { return }
            await focusPosterMetadataStore.loadIfNeeded(metadataRequest)
        }
    }

    // MARK: - A–Z-Sprungleiste (Task 4)

    /// Rechte Rand-Überlagerung von `grid` (Spec 7c/8f) — sitzt innerhalb der ohnehin
    /// reservierten 80-pt-Rand-Kachel (`gridEdgePadding`), braucht keine eigene Breiten-
    /// Reservierung. Nur bei A–Z-Sortierung UND gebautem Index sichtbar; ohne bekannten
    /// `channelCount` bleibt sie leer (s. `syncJumpStateAfterLoad`-Doku).
    @ViewBuilder
    var tvJumpRailOverlay: some View {
        if sort == .nameAsc, !jumpWindow.letters.isEmpty {
            // Rail bekommt den `JumpVisibilityTracker` direkt und
            // berechnet `activeSymbol` selbst — der aktive Buchstabe wird NICHT mehr hier
            // vorberechnet (s. `TVAlphabetJumpRail`-Doku, verhindert Body-Mitreißen bei jedem
            // Karten-Appear/Disappear).
            TVAlphabetJumpRail(letters: jumpWindow.letters, visibilityTracker: jumpVisibilityTracker) { letter in
                jump(to: letter)
            }
            // B-898 R7e: am rechten Außenrand (Rand 80), in der reservierten Spur der Karten.
            .padding(.trailing, GridMetrics(windowWidth: 1_920, isTV: true).margin)
        }
    }
}
