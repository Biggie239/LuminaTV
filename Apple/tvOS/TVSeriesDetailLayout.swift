import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Fokusziele der Serien-Detailseite, die die Seite benennt. Alle anderen Ziele (Staffelchips, Folgen,
/// Besetzung) wählt das System über die Fokusabschnitte.
enum TVSeriesFocusTarget: Hashable {
    /// Der Hauptknopf der Bühne („Weiter: S01 E03“).
    case primary
    /// „Details“ — Startziel einer Serie ohne Folgen (dann fehlt der Hauptknopf).
    case details
    /// Die bevorzugte Folge des Weiterschauen-Einstiegs (B-495): nur diese eine Zeile ist gebunden.
    case preferredEpisode
    /// Der Fassungsknopf (B-908 P4d-2); nur mit Darstellung der Seite.
    case version
    /// Eintrittsbrücke aus der Tab-Leiste (siehe `entryGuide`); bleibt nie länger als einen Fokusschritt gesetzt.
    case entryGuide
}

/// **tvOS-Serien-Detail** (B-533③ Task 2, B-898 R6b): die bildschirmfüllende Bühne der Leinwand-Sprache
/// (`TVDetailStageView`, `kind: .series`) — Szenenbild oder weiche Plakatfassung mit Auslauf, links unten
/// Überzeile, Titel, Meta-Zeile (mit Staffelzahl), Wertung, zwei Zeilen Beschreibung und die Knopfreihe
/// „Weiter: S01 E03“ · Details · Favorit. Darunter stehen Besetzung und „Regie · Drehbuch“
/// (`TVDetailInfoSection`), der Hinweis „Folgenliste vom …“, die Staffelchips (`leinwandChip`) und die
/// Folgenliste (`TVSeriesEpisodeRow`). Reine Anzeige: der Aufrufer (Xtream- und M3U-Screen) behält sämtliche
/// Lade-/Fortschritts-/Playback-Logik, hier kommen nur Werte und Closures an (Muster `TVMovieDetailLayout`).
///
/// **Aufbau und Zeilen:** Szenenbild oder „Plakat“ (Entwurf B) folgen der gespeicherten Darstellung
/// (`arrangement`). Welche Zeilen der Bühne stehen oder reserviert sind, folgt aus `DetailHeadReservation`
/// und den Angaben; der Block steht unten bündig, die Knopfreihe bewegt sich nie.
///
/// **Der Hauptknopf startet IMMER `.automatic`** (Produktentscheid, Design-Spec 8g): kein zweiter „Neu
/// starten“-Knopf und kein Start-Wahl-Dialog in der Bühne — die Folgenliste trägt die Start-Wahl je Zeile. Er
/// ist NIE `.disabled` (B-537); `SeriesDetailScreen.load()` löst den Fortschritt schon vor dem ersten Render auf.
/// Kein `ViewThatFits` und kein zusätzliches `if` um die Knöpfe.
///
/// **Einstieg „Weiterschauen“ (B-495, F3 = a):** `entry` (`TVSeriesEntry`) entscheidet der Aufrufer. Mit
/// `.focusOnEpisode` beginnt der Fokus **auf der bevorzugten Folge**; nur diese Zeile ist an den Fokuszustand der
/// Seite gebunden, das einmalige `scrollTo` bleibt als Sicherung. Den Scroll-Anker (`TVStageScrollAnchor`) fasst das
/// nicht an: Die Rückholung der Bühne gilt von Anfang an (`TVDetailStageChrome`).
///
/// Staffelchips, Hinweis und Folgenliste wohnen in `TVSeriesDetailLayout+Episodes.swift`, die Knopfreihe in
/// `+Buttons` (Dateilängen-Gate); die Member sind deshalb nicht `private` (SE-0169).
struct TVSeriesDetailLayout: View {
    /// Xtream verwendet die Serien-Stream-ID; M3U die Identität aus Quelle, Gruppe und Serien-Key.
    enum FavoriteIdentity {
        case channel(streamID: String, sourceID: UUID, kind: ChannelKind)
        case series(sourceID: UUID, groupTitle: String?, seriesKey: String)
    }

    let title: String
    /// Der Textblock ist noch gehalten (`DetailHeadReveal`); die Knöpfe nennen den Titel trotzdem.
    var isTitleHeld = false
    /// Hinweis über der Folgenliste. Seit B-823 trägt er den Offline-Hinweis „Keine Verbindung — Folgenliste vom
    /// <Datum>“; sonst `nil`.
    let contextTitle: String?
    let sceneURL: String?
    let posterURL: String?
    let meta: DetailMetaRow.Content
    let ratings: [DetailRating]
    let description: String?
    /// Besetzung, Regie und Drehbuch aus denselben Quellen wie auf iOS; leer blendet den Block aus.
    var cast: [CastMember] = []
    var director: String?
    var writers: [String] = []
    /// Vorformatiertes Hauptknopf-Label; `nil`, wenn die Serie keine Episoden hat.
    let callToActionLabel: String?
    /// Startet IMMER mit `.automatic` (s. Typ-Doku) — deshalb kein `PlaybackResumePolicy`-Parameter.
    let onPlayCallToAction: () -> Void
    /// `nil` lässt den Favoriten ganz weg (M3U ohne gültige `sourceID` — Quelle entfernt, dieselbe Bedingung wie
    /// der iOS-Toolbar-Stern in `M3USeriesDetailScreen.body`).
    let favoriteIdentity: FavoriteIdentity?
    /// „Details“ öffnet das Info-Blatt (Navigation liegt beim Aufrufer).
    let onDetails: () -> Void
    /// Geordnete Staffel-Label (leer oder genau eines: keine Chip-Reihe, Muster `SeriesSeasonSegmentRow`).
    let seasonLabels: [String]
    @Binding var selectedSeasonLabel: String?
    /// Die Episoden der Serie — alle Staffeln oder nur die gezeigte (B-1001: bei sehr vielen Folgen baut die Seite nur
    /// diese). Die Liste filtert selbst auf `selectedSeasonLabel`; die Folgenzahl steht nur im aktiven Chip und zählt
    /// deshalb nur die gezeigte Staffel.
    let presentations: [SeriesEpisodePresentation]
    /// Einstieg (Weiterschauen oder normal), vom Aufrufer entschieden (`Self.entry(...)`).
    let entry: TVSeriesEntry
    let onPlayEpisode: (String, PlaybackResumePolicy) -> Void
    /// Szenenbild- oder Plakat-Aufbau (Entwurf B), aus der gespeicherten Darstellung.
    let arrangement: TVDetailStageMetrics.Arrangement
    /// Läuft noch ein Ladeversuch? Dann halten Meta, Wertung und Beschreibung ihren Platz.
    let reservation: DetailHeadReservation
    /// B-889-Rückfall: Meldet einen endgültigen Ladefehler des Bildes (Adresse, Art).
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// Die Fassungswahl der Seite (B-908 P4d-2): Darstellung unter dem Stempel von jetzt, `nil` ohne Wahl — dann steht kein
    /// Knopf in der Reihe. Die Auswahl löst die Seite auf (`chooseVersion`).
    var version: DetailVersionPresentation?
    var onSelectVersion: (DetailVersionChoice) -> Void = { _ in }
    /// Der Stern-Platz (B-908 P5b-3c): mit Wert steht `TitleFavoriteSlot` (eine Ansicht, ein Knopf, stabile Identität); ohne Wert
    /// (Hülle, Naht oder Nutzerschalter aus) wörtlich der heutige Stern. Der Wert hängt nicht am Deck.
    var titleFavorite: TVTitleFavorite?
    /// Pro-Zeile-Start-Wahl — Closure statt eines rohen `[String: Bool]`, damit `progressSnapshots` beim Aufrufer
    /// bleibt.
    let requiresStartChoice: (_ streamID: String) -> Bool
    /// Die Bindung des Start-Dialogs je Folge (B-908 P5d-3a, F2), nach der Kennung der Darstellung (`presentation.id`);
    /// reiner Durchreicher an `TVSeriesEpisodeRow`. Vorgabe: keine Bindung — dann wörtlich der bisherige Weg.
    var startChoice: (_ episodeID: String) -> StartChoiceBinding? = { _ in nil }

    @Environment(\.colorScheme) var colorScheme
    @State private var didPerformInitialScroll = false
    /// Ist der Folgenfokus des Einstiegs noch nicht angekommen? Solange gilt er auch als Startziel der Bühne; danach
    /// wieder der Hauptknopf (Rückkehr von unten).
    @State private var episodeStartPending = true
    @FocusState var focusedControl: TVSeriesFocusTarget?
    /// Der Fokus liegt irgendwo in der Bühne (Knopfreihe; gesetzt vom Rahmen `TVDetailStageChrome`).
    @FocusedValue(\.tvDetailStageHasFocus) private var stageHasFocus

    var body: some View {
        GeometryReader { proxy in
            let grid = GridMetrics(windowWidth: proxy.size.width, isTV: true)
            let leadingInset = proxy.safeAreaInsets.leading + grid.margin
            let metrics = Self.stageMetrics(
                for: proxy, arrangement: arrangement, rows: rows, contentLeading: leadingInset
            )
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        stage(metrics: metrics)
                        belowStage(grid: grid, safeArea: proxy.safeAreaInsets)
                    }
                }
                .onAppear { performInitialScrollIfNeeded(using: scrollProxy) }
            }
            .defaultFocus($focusedControl, startTarget)
        }
        // Der Boden steht unter der ganzen Seite — auch unter Besetzung und Folgen (Plan 4.3).
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
        .ignoresSafeArea()
    }

    // MARK: - Rechnung

    /// Maße der Bühne aus dem Bildschirm; geteilt mit dem Ladezustand (`TVSeriesStateViews`).
    static func stageMetrics(
        for proxy: GeometryProxy, arrangement: TVDetailStageMetrics.Arrangement,
        rows: TVDetailStageMetrics.Rows, contentLeading: CGFloat
    ) -> TVDetailStageMetrics {
        let grid = GridMetrics(windowWidth: proxy.size.width, isTV: true)
        return TVDetailStageMetrics(
            arrangement: arrangement, screen: proxy.size,
            // Mindestens der Sicherheitsrand der Apple TV (60): Ein Elternteil, der den oberen Rand nicht meldet
            // (Prüfstand, Tab-Leiste), ließe das Plakat sonst bei 80 statt bei 140 beginnen (Sichtprobe R6a).
            safeTop: max(proxy.safeAreaInsets.top, grid.verticalMargin),
            safeBottom: proxy.safeAreaInsets.bottom,
            contentLeading: contentLeading, rows: rows
        )
    }

    /// Welche Zeilen der Bühne stehen: solange ein Ladeversuch läuft reserviert, danach nur mit Angaben. Die Serie
    /// hat keinen Fortschrittsbalken (Fortschritt steht in den Folgenzeilen).
    private var rows: TVDetailStageMetrics.Rows {
        TVDetailStageMetrics.Rows(
            meta: reservation.reservesMeta(hasMeta: meta.hasAny),
            ratings: reservation.reservesRatings(hasRatings: !ratings.isEmpty),
            description: reservation.reservesDescription(hasDescription: DisplayArtworkPriority.usable(description) != nil),
            progress: false
        )
    }

    /// Die Folgen, die die Liste jetzt zeigt: bei einer einzigen Staffel alle, sonst die der gewählten Staffel.
    static func visiblePresentations(
        _ presentations: [SeriesEpisodePresentation], seasonLabels: [String], selectedSeasonLabel: String?
    ) -> [SeriesEpisodePresentation] {
        guard seasonLabels.count > 1 else { return presentations }
        return presentations.filter { $0.episode.seasonLabel == selectedSeasonLabel }
    }

    /// Der Einstieg aus der bevorzugten Folge des Weiterschauen-Einstiegs — **vom Aufrufer** gerufen, der Staffel
    /// und Liste kennt. Ohne bevorzugte Folge oder bei einer Folge außerhalb der gezeigten Staffel: normal.
    static func entry(
        preferredEpisodeID: String?, presentations: [SeriesEpisodePresentation],
        seasonLabels: [String], selectedSeasonLabel: String?
    ) -> TVSeriesEntry {
        TVSeriesEntry.resolve(
            preferredEpisodeID: preferredEpisodeID,
            visibleEpisodeIDs: visiblePresentations(
                presentations, seasonLabels: seasonLabels, selectedSeasonLabel: selectedSeasonLabel
            ).map(\.id)
        )
    }

    var visiblePresentations: [SeriesEpisodePresentation] {
        Self.visiblePresentations(presentations, seasonLabels: seasonLabels, selectedSeasonLabel: selectedSeasonLabel)
    }

    /// Der Hauptknopf; ohne Folgen (und damit ohne Hauptknopf) „Details“; beim Weiterschauen die Folge.
    private var startTarget: TVSeriesFocusTarget {
        if entry.focusedEpisodeID != nil { return .preferredEpisode }
        return callToActionLabel == nil ? .details : .primary
    }

    /// Wohin der Fokus geht, wenn der Fassungsknopf unter ihm entfällt: der Hauptknopf, ohne Folgen „Details“.
    private var buttonRowFallback: TVSeriesFocusTarget {
        callToActionLabel == nil ? .details : .primary
    }

    /// Startziel der Bühne selbst, mit Priorität: Die Rückkehr von unten landet auf dem Hauptknopf (Muster
    /// Start-Bühne). Beim Weiterschauen-Einstieg gilt bis zur Ankunft des Fokus die Folge.
    private var stageTarget: TVSeriesFocusTarget {
        if episodeStartPending, entry.focusedEpisodeID != nil { return .preferredEpisode }
        return callToActionLabel == nil ? .details : .primary
    }

    var hasContentBelowStage: Bool {
        DetailStageContent.seriesHasContentBelow(
            hasInfoSection: hasInfoSection, seasonCount: seasonLabels.count, visibleEpisodeCount: visiblePresentations.count
        )
    }

    private var hasInfoSection: Bool {
        TVDetailInfoSection.hasContent(cast: cast, director: director, writers: writers)
    }

    /// B-495: scrollt EINMALIG (pro Lebenszeit) zur bevorzugten Folge — als Sicherung neben dem Folgenfokus.
    private func performInitialScrollIfNeeded(using proxy: ScrollViewProxy) {
        guard !didPerformInitialScroll, let id = entry.focusedEpisodeID else { return }
        didPerformInitialScroll = true
        proxy.scrollTo(id, anchor: .top)
    }

    // MARK: - Bühne

    /// Die Bühne hängt nur an der Bildschirmhöhe, nie an Titel, Beschreibung oder nachgeladenen Daten.
    private func stage(metrics: TVDetailStageMetrics) -> some View {
        TVDetailStageView(
            metrics: metrics,
            kind: .series,
            title: title,
            isTitleHeld: isTitleHeld,
            meta: meta,
            ratings: ratings,
            descriptionText: description,
            sceneURL: sceneURL,
            posterURL: posterURL,
            progressFraction: nil,
            onImageUnavailable: onImageUnavailable,
            notice: { EmptyView() },
            actions: { buttonRow }
        )
        .frame(width: metrics.screen.width, height: metrics.stageHeight, alignment: .top)
        .background(DesignTokens.background(for: colorScheme))
        // Pfeil nur, wenn unter der Bühne etwas Erreichbares folgt; die Haarlinie entfällt (A1).
        .modifier(TVDetailStageChrome(hasContentBelow: hasContentBelowStage))
        .overlay(alignment: .bottom) { entryGuide(metrics: metrics) }
        // Mit Priorität gilt das Startziel auch bei der Rückkehr von unten.
        .defaultFocus($focusedControl, stageTarget, priority: .userInitiated)
        // Die Brücke leitet ihren Fokus sofort an den Hauptknopf weiter; die Ankunft des Folgenfokus beendet die
        // Sonderrolle der Folge als Startziel der Bühne.
        .onChange(of: focusedControl) { oldValue, newValue in
            if newValue == .entryGuide { focusedControl = callToActionLabel == nil ? .details : .primary }
            if newValue == .preferredEpisode { episodeStartPending = false }
            // Der Fassungsknopf entfiel unter dem Fokus (Stempelwechsel): Der Fokus bleibt in der Knopfreihe (A4).
            if oldValue == .version, newValue == nil, version == nil { focusedControl = buttonRowFallback }
        }
        .onChange(of: version == nil) { _, isGone in
            if isGone, focusedControl == .version { focusedControl = buttonRowFallback }
        }
        // Aus den Reihen darunter trifft „nach oben“ die Knopfreihe, egal wie weit rechts der Fokus steht.
        .focusSection()
    }

    /// **Eintrittsbrücke aus der Tab-Leiste** (Muster Film-Bühne und `TVHomeHeroStage.entryGuide`, B-862): ein 2 pt
    /// hoher, unsichtbarer Fokusanker direkt über der Knopfreihe, fokussierbar nur, solange der Fokus außerhalb der
    /// Bühne liegt — so landet „Runter“ aus der Tab-Leiste auf dem Hauptknopf, und „Hoch“ von dort erreicht die
    /// Tab-Leiste.
    private func entryGuide(metrics: TVDetailStageMetrics) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: TVHomeStageMetrics.entryGuideHeight)
            .contentShape(Rectangle())
            .focusable(stageHasFocus != true || focusedControl == .entryGuide)
            .focusEffectDisabled()
            .focused($focusedControl, equals: .entryGuide)
            .accessibilityHidden(true)
            .padding(.bottom, metrics.entryGuideBottomInset)
    }

    // MARK: - Unter der Bühne

    /// Besetzung, „Regie · Drehbuch“, dann Hinweis, Staffelchips und Folgenliste; Abschnitt zu Abschnitt ein
    /// Rollenabstand (64), unten der Sicherheitsrand dazu, weil das Layout bis an die Bildschirmkante läuft.
    private func belowStage(grid: GridMetrics, safeArea: EdgeInsets) -> some View {
        VStack(alignment: .leading, spacing: grid.stageToFirstSection) {
            if hasInfoSection {
                TVDetailInfoSection(cast: cast, director: director, writers: writers)
            }
            episodeSection
        }
        .padding(.top, grid.stageToFirstSection)
        .padding(.leading, safeArea.leading + grid.margin)
        .padding(.trailing, safeArea.trailing + grid.margin)
        .padding(.bottom, grid.verticalMargin + safeArea.bottom)
    }
}
