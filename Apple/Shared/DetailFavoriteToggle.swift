import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// Favoriten-Stern für Detailseiten (B-458, aus `DetailComponents.swift` ausgelagert — reine
// Datei-Aufteilung, kein Verhaltensunterschied, siehe dortiger Kommentar zur 400-Zeilen-Grenze).
// MARK: - DetailFavoriteToggle

/// Favoriten-Stern für Detailseiten (B-458): KEINE neue Favoriten-Logik — nur eine dritte
/// Andockstelle für die bestehende Mechanik (`FavoriteRepository`/`FavoriteChannel`, B-428/B-401)
/// neben Kanal-Zeilen (`ChannelGroupScreen`) und Poster-Kacheln (`CatalogGroupGridScreen`).
/// Eigener `@Query`, auf genau diesen einen Kanal/Film/Serien-Datensatz zugeschnitten (Muster
/// `CatalogGroupGridScreen.favoriteStreamIDs`, nur auf ein Element verengt) — reagiert live auf
/// Toggle UND CloudKit-Sync, ohne dass der Aufrufer selbst einen `@Query` pflegen muss.
///
/// Für Film (`MovieDetailScreen`) und Xtream-Serie (`SeriesDetailScreen`) verdrahtet; M3U-Serien
/// haben seit B-463 ihr eigenes Pendant `SeriesDetailFavoriteToggle` (unten) — dort ist die
/// Identität `(sourceID, Gruppe, seriesKey)` statt einer Kanal-`streamID`.
struct DetailFavoriteToggle: View {
    /// Darstellung: `.star` (Default — iOS/iPadOS-Toolbar-Stern) oder `.tvRoundButton`
    /// (B-533③ Task 1: 64er-Rundbutton in der tvOS-Button-Reihe, ersetzt den Toolbar-Stern dort,
    /// siehe `MovieDetailScreen.content`s tvOS-Zweig). Dieselbe `@Query`/Toggle-Mechanik trägt
    /// beide Darstellungen — nur die Optik unterscheidet sich.
    enum Style {
        case star
        case tvRoundButton
    }

    let channelStreamID: String
    let sourceID: UUID
    let kind: ChannelKind
    var style: Style = .star
    /// Prüfnaht (nur Tests, P7-4): meldet den Favoritenzustand, den dieser Stern zeigt. In der App `nil`.
    var probe: (any TitleFavoriteObserving)?

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var matches: [FavoriteChannel]

    init(channelStreamID: String, sourceID: UUID, kind: ChannelKind, style: Style = .star, probe: (any TitleFavoriteObserving)? = nil) {
        self.probe = probe
        self.channelStreamID = channelStreamID
        self.sourceID = sourceID
        self.kind = kind
        self.style = style
        let kindRaw = kind.rawValue
        _matches = Query(filter: #Predicate<FavoriteChannel> {
            $0.channelStreamID == channelStreamID && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
        })
    }

    private var isFavorite: Bool { !matches.isEmpty }

    @ViewBuilder
    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = probe?.observeBaseState(isFavorite: isFavorite)
        switch style {
        case .star:
            starButton
        case .tvRoundButton:
            tvRoundButton
        }
    }

    private var starButton: some View {
        Button {
            toggle()
        } label: {
            // Unfavorisiert bleibt ungefärbt (erbt Tint/`toolbarColorScheme` wie der System-
            // Zurück-Button); favorisiert bekommt dasselbe Gold wie der Poster-Stern-Badge
            // (`CatalogGroupGridScreen`) — deutlich erkennbar auf Backdrop UND warmer Neutrale.
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? .yellow : .primary)
        }
        .accessibilityLabel(Text(axLabel))
    }

    /// **Apple TV (B-898 R6a): Symbol-Kapsel im Sekundärstil** — gefüllter Stern bei Favorit (nicht nur
    /// Farbe: Der Zustand steht im Symbol und in der Ansage), kein Amber, kein Glas, keine Vergrößerung
    /// (Fokusring wie bei „Details“, Nutzerentscheid E8). Dieselbe Mechanik wie die Toolbar-Variante.
    /// Diese Datei kompiliert für BEIDE Plattformen (Shared); der `#else`-Zweig ist unerreichbar (der
    /// Aufrufer wählt `.tvRoundButton` nur im tvOS-Zweig), muss aber kompilieren.
    @ViewBuilder
    private var tvRoundButton: some View {
        #if os(tvOS)
        Button(action: toggle) {
            Image(systemName: isFavorite ? "star.fill" : "star")
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        .accessibilityLabel(Text(axLabel))
        #else
        starButton
        #endif
    }

    private var axLabel: LocalizedStringKey {
        isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen"
    }

    /// Schreiben ist selten (Nutzer-Interaktion, kein Hot Path) — frischer `FavoriteRepository`
    /// pro Aufruf (Muster `CatalogGroupGridScreen.toggleFavorite`).
    private func toggle() {
        let container = modelContext.container
        let streamID = channelStreamID
        let source = sourceID
        let favoriteKind = kind
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                try await FavoriteRepository.make(modelContainer: container).toggle(
                    channelStreamID: streamID, sourceID: source, kind: favoriteKind, lockBox: lockBox
                )
            } catch {
                logQuietFailure(error, "DetailFavoriteToggle.toggle")
            }
        }
    }
}

// MARK: - SeriesDetailFavoriteToggle (B-463)

/// Favoriten-Stern für die M3U-Seriendetailseite: dieselbe Optik und Live-Mechanik wie
/// `DetailFavoriteToggle`, nur mit der Serien-Identität `(sourceID, Gruppe, seriesKey)`
/// statt einer Kanal-`streamID` (B-463).
///
/// **`style` (B-533③ Task 3):** dieselbe `DetailFavoriteToggle.Style`-Enum, damit
/// `TVSeriesDetailLayout` den Rundbutton-Slot unabhängig von der zugrunde liegenden
/// Favoriten-Identität (Kanal- vs. Serien-Schlüssel) mit `.tvRoundButton` befüllen kann —
/// M3U-Serien haben KEINE stabile Serien-Stream-ID (nur Episoden haben eine), die Identität
/// bleibt deshalb `seriesKey`-basiert wie im Serien-Grid (`SeriesGroupGridScreen+CardActions`),
/// nur die Darstellung wechselt.
struct SeriesDetailFavoriteToggle: View {
    let sourceID: UUID
    let groupTitle: String?
    let seriesKey: String
    var style: DetailFavoriteToggle.Style = .star
    /// Prüfnaht (nur Tests, P7-4): meldet den Favoritenzustand, den dieser Stern zeigt. In der App `nil`.
    var probe: (any TitleFavoriteObserving)?

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var matches: [FavoriteChannel]

    init(
        sourceID: UUID, groupTitle: String?, seriesKey: String,
        style: DetailFavoriteToggle.Style = .star, probe: (any TitleFavoriteObserving)? = nil
    ) {
        self.probe = probe
        self.sourceID = sourceID
        // Leergruppen-Fold: Legacy-Snapshots können `""` tragen — der
        // Stern muss denselben Favoriten sehen wie das Grid (nil-Bucket-Regel des Repositories).
        self.groupTitle = FavoriteRepository.foldedSeriesGroup(groupTitle)
        self.seriesKey = seriesKey
        self.style = style
        let kindRaw = ChannelKind.series.rawValue
        // Query über drei Bedingungen, Gruppen-Fold in Swift (`isFavorite`) — eine vierte
        // Predicate-Bedingung sprengt den Type-Checker (Muster `SeriesDirectory.fetchEpisodes`).
        _matches = Query(filter: #Predicate<FavoriteChannel> {
            $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey == seriesKey
        })
    }

    private var isFavorite: Bool {
        matches.contains { FavoriteRepository.foldedSeriesGroup($0.seriesGroupTitle) == groupTitle }
    }

    @ViewBuilder
    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = probe?.observeBaseState(isFavorite: isFavorite)
        switch style {
        case .star:
            starButton
        case .tvRoundButton:
            tvRoundButton
        }
    }

    private var starButton: some View {
        Button {
            toggle()
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? .yellow : .primary)
        }
        .accessibilityLabel(Text(axLabel))
    }

    /// **Apple TV (B-898 R6b):** wie `DetailFavoriteToggle.tvRoundButton` — Symbol-Kapsel im Sekundärstil, gefüllter
    /// Stern bei Favorit, kein Amber, kein Glas, keine Vergrößerung. Diese Datei kompiliert für BEIDE Plattformen;
    /// der `#else`-Zweig ist unerreichbar (Aufrufer wählt `.tvRoundButton` nur im tvOS-Zweig), muss aber
    /// kompilieren.
    @ViewBuilder
    private var tvRoundButton: some View {
        #if os(tvOS)
        Button(action: toggle) {
            Image(systemName: isFavorite ? "star.fill" : "star")
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        .accessibilityLabel(Text(axLabel))
        #else
        starButton
        #endif
    }

    private var axLabel: LocalizedStringKey {
        isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen"
    }

    private func toggle() {
        let container = modelContext.container
        let source = sourceID
        let group = groupTitle
        let key = seriesKey
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                try await FavoriteRepository.make(modelContainer: container).toggleSeries(
                    sourceID: source, groupTitle: group, seriesKey: key, lockBox: lockBox
                )
            } catch {
                logQuietFailure(error, "SeriesDetailFavoriteToggle.toggle")
            }
        }
    }
}
