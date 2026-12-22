import SwiftUI
import IPTVDesignSystem

/// tvOS-Landschaftskarte der Weiterschauen-Rail (B-533 ①, Handoff-Design 8a) — ersetzt NUR für
/// die `HomeRail.continueRailID`-Rail die bisherige Portrait-Darstellung über
/// `ContentRailStrip`/`ContentPosterCard` (`HomeScreen+TVLayout.swift` verdrahtet diese Karte).
/// B-898 R2: Querkarte nach dem Raster (491 × 276, Radius 16, Amber-Fortschrittsbalken 8 pt unten IM
/// Bild über `LandscapeCardArtwork`), Untertitel in der Rolle „Beschreibung“ unter der Karte aus `card.item.title` + `card.caption` (B-511-Bündeltexte, „Serie — Episode" bereits im
/// Titel-Snapshot kombiniert). Kontextmenü „Aus Weiterschauen entfernen" (B-436) bleibt.
///
/// Reine Anzeige (B-472/B-481-Performance-Grenze bleibt gewahrt): liest ausschließlich das
/// bereits fertige `HomeCard` aus `railData` — kein Join/Poster-Read hier. `CachedPosterImage`
/// (IPTVDesignSystem) ist seit B-533-1-Fix `public` — dieselbe Karte nutzt
/// jetzt denselben gecachten Ladeweg wie `ContentPosterCard` statt eines zuvor genutzten
/// `AsyncImage` ohne warmen Cache/Fade (Cross-Rail-Cache-Miss + Motion-Inkonsistenz zu B-455).
struct TVContinueWatchingCard: View {
    let card: HomeCard
    let onSelect: () -> Void
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// Das Raster des Apple TV (B-898 R2, Plan 4.3): Querkarte 16:9 mit 3 ganzen und einer halben
    /// Karte je Reihe, Abstand 40, Rand 80.
    private static let grid = GridMetrics(windowWidth: 1_920, isTV: true)
    /// Auch das Vorwärmen beim Quellenwechsel liest diese Maße (B-710). Zwei Kopien derselben
    /// Zahl sind hier schon einmal auseinandergelaufen: Die Vorwärmung nahm die Hochkant-
    /// Postergröße an, der Bildspeicher prüft aber die längste Kante — die Karten luden nach.
    static let cardSize = grid.landscapeRailCardSize
    /// Abstand der Karten in `HomeScreen+TVLayout.tvContinueWatchingRail` (Spaltenabstand des Rasters).
    static let cardSpacing: CGFloat = grid.columnGap
    private static let cardWidth: CGFloat = cardSize.width
    private static let cardHeight: CGFloat = cardSize.height

    var body: some View {
        VStack(alignment: .leading, spacing: CardMetrics.cardToText) {
            Button(action: onSelect) {
                // Bild, Fortschritt (8 pt Amber) und Rückfall (Plakat eingepasst auf Fläche 2) kommen
                // aus dem gemeinsamen Baustein; der Knopf mit Fokusring gehört dieser Karte.
                LandscapeCardArtwork(item: card.item, width: Self.cardWidth, height: Self.cardHeight)
            }
            // Der Ring folgt dem Radius der Karte (B-576).
            .buttonStyle(.iptvTvFocus(cornerRadius: CardMetrics.radius))
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityValue(accessibilityValueText)

            // Rein visuell (Handoff 8a) — dieselben Rohwerte spricht bereits das Button-Label
            // (`accessibilityLabelText`) einmal aus; ohne `accessibilityHidden` würde VoiceOver
            // Titel + Unterschrift beim Vorbeiwischen ein zweites Mal separat vorlesen.
            Text(subtitleText)
                .font(TextRole.description.font.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
                .accessibilityHidden(true)
                .frame(width: Self.cardWidth, height: CardMetrics.titleLineHeight, alignment: .leading)
        }
        // Kontextmenü umschließt Karte + Untertitel (Muster `ContentRailStrip`s Per-Entry-VStack) —
        // „Aus Weiterschauen entfernen" ist der EINZIGE Eintrag, keine `@FocusState`-Manipulation
        // zwingt den Anfangsfokus dorthin (identisches Verhalten zum bestehenden Portrait-Menü).
        .contextMenu {
            Button(role: .destructive, action: onRemove) {
                Label("Aus Weiterschauen entfernen", systemImage: "eye.slash")
            }
        }
    }

    // MARK: - Texte

    /// Gemeinsame Fallback-Prüfung für `subtitleText`/`accessibilityLabelText` (B-533-1):
    /// `card.caption` zählt nur, wenn tatsächlich gesetzt UND nicht leer — beide
    /// Texte leiten sich aus demselben normalisierten Wert ab statt die Prüfung zu verdoppeln.
    private var normalizedCaption: String? {
        guard let caption = card.caption, !caption.isEmpty else { return nil }
        return caption
    }

    /// „<Titel> · <Unterschrift>" (Handoff 8a) — `card.caption` trägt bereits die vorberechnete
    /// „Noch X Min"-/B-511-Bündeltext-Form (`remainingMinutesCaption`/`continueCards`); Episoden-
    /// Titel sind über `EpisodeDisplayTitle` bereits „Serie — Episode" kombiniert.
    private var subtitleText: String {
        guard let caption = normalizedCaption else { return card.item.title }
        return "\(card.item.title) · \(caption)"
    }

    /// VoiceOver (Plan 8): ein Element je Karte — Titel, Meta und Restzeit im Label, der Fortschritt
    /// als lokalisierter Wert (`CardAccessibility`).
    private var accessibilityLabelText: Text {
        Text(verbatim: CardAccessibility.label(parts: [
            card.item.title, PosterMetaLine.text(parts: [card.item.genre, card.item.year]), normalizedCaption
        ]))
    }

    private var accessibilityValueText: Text {
        Text(verbatim: CardAccessibility.progressValue(card.item.watchProgress) ?? "")
    }
}

/// B-959: Das Kontextmenü gibt den Fokus an seine Ursprungskarte zurück. Verschwindet sie,
/// bekommt der nächste noch vorhandene Nachbar den Fokus, am Ende der vorige.
struct TVRemovalFocus<Content: View>: View {
    let ids: [String]
    typealias Begin = (String) -> (@MainActor () -> Void)
    @ViewBuilder let content: (FocusState<String?>.Binding, @escaping Begin) -> Content

    @FocusState private var focused: String?
    @State private var removal = RemovalFocus()
    @State private var retryTask: Task<Void, Never>?

    var body: some View {
        content($focused) { id in
            retryTask?.cancel()
            let token = removal.begin(id)
            return { removal.failed(token) }
        }
        .onChange(of: ids) { old, new in
            if let neighbour = removal.neighbour(from: old, to: new, focused: focused) {
                focused = neighbour
                retryTask?.cancel()
                retryTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    if let target = removal.consumePendingTarget(focused: focused) {
                        focused = target
                    }
                }
            }
        }
        .onChange(of: focused) { _, current in
            removal.focusChanged(current)
            if !removal.isFocusing { retryTask?.cancel() }
        }
        .onDisappear {
            retryTask?.cancel()
            removal = RemovalFocus()
        }
    }
}
