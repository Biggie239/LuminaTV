import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// tvOS-Film-Detail (B-533③ Task 1, B-898 R6a): die bildschirmfüllende Bühne der Leinwand-Sprache
/// (`TVDetailStageView`) — Bild oder weiche Plakatfassung mit Auslauf, links unten Überzeile, Titel,
/// Meta-Zeile, Wertung, zwei Zeilen Beschreibung, Fortschrittsbalken und die Knopfreihe. Darunter
/// stehen Besetzung und „Regie · Drehbuch“ (`TVDetailInfoSection`); der volle Beschreibungstext steht im
/// Info-Blatt hinter „Details“. Reine Anzeige: `MovieDetailScreen` behält sämtliche Lade-/Fortschritts-
/// Logik, hier kommen nur Werte und Closures an (Muster `TVHomeHeroStage`). Der Tipp auf „Abspielen“ geht an
/// `onPrimaryTap`; was er auslöst (Nachholen des Fortschritts, Start, Standbereitschaft), entscheidet die Seite.
///
/// **Aufbau und Zeilen:** Szenenbild oder „Plakat“ (Entwurf B) folgen der gespeicherten Darstellung
/// (`arrangement`). Welche Zeilen stehen oder reserviert sind, folgt aus `DetailHeadReservation` und den
/// Angaben (`rows`); der Block steht unten bündig, die Knopfreihe bewegt sich nie. Der Hinweis (Laden,
/// Fehler) steht an der Stelle der Beschreibung.
///
/// **Fokus-korrektes CTA-Gating (B-537-Klasse vermeiden):** der primäre CTA („Fortsetzen“/„Abspielen“)
/// ist NIE `.disabled` — auf tvOS wären deaktivierte Buttons dadurch vom Fokus ausgeschlossen (der Bug
/// hinter B-537). Stattdessen sichert die Seite den TAP ab (`primaryTapped`); der Knopf ist nur gedimmt,
/// solange er nicht bereit ist (`isStartReady`). Kein
/// `ViewThatFits` und kein zusätzliches `if` um die Knöpfe: Ihre Identität (und damit der Fokus) bleibt
/// über jeden Zustandswechsel erhalten.
struct TVMovieDetailLayout<StateNotice: View>: View {
    let title: String
    /// Der Textblock ist noch gehalten (`DetailHeadReveal`); die Knöpfe nennen den Titel trotzdem.
    var isTitleHeld = false
    let sceneURL: String?
    let posterURL: String?
    let meta: DetailMetaRow.Content
    let ratings: [DetailRating]
    let plot: String?
    let cast: [CastMember]
    let director: String?
    let writers: [String]
    let resumeSnapshot: WatchProgressSnapshot?
    let requiresStartChoice: Bool
    /// Ob der Start bereit ist (Fortschritt aufgelöst und, mit Fassungswahl, der Titelstand erledigt): Solange nicht,
    /// ist nur die Füllung des Hauptknopfs gedimmt (TV3); der Knopf bleibt fokussierbar.
    let isStartReady: Bool
    let favoriteStreamID: String
    let favoriteSourceID: UUID
    let favoriteKind: ChannelKind
    /// Szenenbild- oder Plakat-Aufbau (Entwurf B), aus der gespeicherten Darstellung.
    let arrangement: TVDetailStageMetrics.Arrangement
    /// Läuft noch ein Ladeversuch? Dann halten Meta, Wertung und Beschreibung ihren Platz.
    let reservation: DetailHeadReservation
    /// Steht anstelle der Beschreibung eine Meldung (Fehler)? Dann behält die Zeile ihren Platz.
    let showsNotice: Bool
    /// „Neu starten“: Die Seite entscheidet (gleiche Bereitschaft wie der Hauptknopf).
    let onRestart: () -> Void
    /// Der Tipp auf den Hauptknopf: Die Seite entscheidet über Nachholen des Fortschritts und Start.
    let onPrimaryTap: () -> Void
    /// „Details“ öffnet das Info-Blatt (Navigation liegt beim Aufrufer).
    let onDetails: () -> Void
    /// B-889-Rückfall: Meldet einen endgültigen Ladefehler des Bildes (Adresse, Art).
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// Die Fassungswahl der Seite (B-908 P4d-2): Darstellung unter dem Stempel von jetzt, `nil` ohne Wahl (Betriebsart aus, eine
    /// Fassung, Tor zu) — dann steht kein Knopf in der Reihe. Die Auswahl löst die Seite auf (`chooseVersion`).
    var version: DetailVersionPresentation?
    var onSelectVersion: (DetailVersionChoice) -> Void = { _ in }
    /// Der Stern-Platz (B-908 P5b-3c): mit Wert steht `TitleFavoriteSlot` (eine Ansicht, ein Knopf, stabile Identität); ohne Wert
    /// (Hülle, Naht oder Nutzerschalter aus) wörtlich der heutige Stern. Der Wert hängt nicht am Deck.
    var titleFavorite: TVTitleFavorite?
    @ViewBuilder let stateNotice: () -> StateNotice

    // Nicht `private` (SE-0169, B-583): Die Knopfreihe wohnt in `TVMovieDetailLayout+Buttons.swift`
    // (Datei-Längen-Gate) und braucht den Fokuszustand.
    @FocusState var focusedControl: FocusTarget?

    /// `.entryGuide` ist nur die Eintrittsbrücke (siehe `entryGuide`) und bleibt nie länger als einen
    /// Fokusschritt gesetzt. `.version` ist der Fassungsknopf (nur mit Darstellung).
    enum FocusTarget: Hashable { case primary, version, entryGuide }
    /// Der Fokus liegt irgendwo in der Bühne (Knopfreihe; gesetzt vom Rahmen `TVDetailStageChrome`).
    @FocusedValue(\.tvDetailStageHasFocus) private var stageHasFocus

    var body: some View {
        GeometryReader { proxy in
            let grid = GridMetrics(windowWidth: proxy.size.width, isTV: true)
            let leadingInset = proxy.safeAreaInsets.leading + grid.margin
            let metrics = stageMetrics(for: proxy, contentLeading: leadingInset)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    stage(metrics: metrics)
                    if hasInfoSection {
                        TVDetailInfoSection(cast: cast, director: director, writers: writers)
                            .padding(.top, grid.stageToFirstSection)
                            .padding(.leading, leadingInset)
                            .padding(.trailing, proxy.safeAreaInsets.trailing + grid.margin)
                            // Wie in der Bühne: der untere Sicherheitsrand kommt dazu, seit das Layout
                            // bis an die Bildschirmkante läuft.
                            .padding(.bottom, grid.verticalMargin + proxy.safeAreaInsets.bottom)
                    }
                }
            }
            .defaultFocus($focusedControl, .primary)
        }
        // Der Boden steht unter der ganzen Seite — auch unter Besetzung und Regie: keine eigene Fläche, keine
        // harte Kante zwischen Bühne und Abschnitt (Plan 4.3), gleich welcher Elternteil dahinter liegt.
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
        .ignoresSafeArea()
    }

    private var hasInfoSection: Bool {
        TVDetailInfoSection.hasContent(cast: cast, director: director, writers: writers)
    }

    private var hasPlot: Bool {
        DisplayArtworkPriority.usable(plot) != nil
    }

    /// Welche Zeilen der Bühne stehen: solange ein Ladeversuch läuft reserviert, danach nur mit Angaben.
    /// Der Fortschrittsbalken steht nur mit gespeichertem Fortsetzungspunkt.
    private var rows: TVDetailStageMetrics.Rows {
        TVDetailStageMetrics.Rows(
            meta: reservation.reservesMeta(hasMeta: meta.hasAny),
            ratings: reservation.reservesRatings(hasRatings: !ratings.isEmpty),
            description: reservation.reservesDescription(hasDescription: hasPlot || showsNotice),
            progress: requiresStartChoice && progressFraction != nil
        )
    }

    private func stageMetrics(for proxy: GeometryProxy, contentLeading: CGFloat) -> TVDetailStageMetrics {
        TVDetailStageMetrics(
            arrangement: arrangement, screen: proxy.size,
            // Mindestens der Sicherheitsrand der Apple TV (60): Ein Elternteil, der den oberen Rand nicht meldet
            // (Prüfstand, Tab-Leiste), ließe das Plakat sonst bei 80 statt bei 140 beginnen (Sichtprüfung R6a).
            safeTop: max(proxy.safeAreaInsets.top, GridMetrics(windowWidth: proxy.size.width, isTV: true).verticalMargin),
            safeBottom: proxy.safeAreaInsets.bottom,
            contentLeading: contentLeading, rows: rows
        )
    }

    /// Die Bühne hängt nur an der Bildschirmhöhe, nie an Titel, Beschreibung oder nachgeladenen Daten.
    private func stage(metrics: TVDetailStageMetrics) -> some View {
        TVDetailStageView(
            metrics: metrics,
            kind: .film,
            title: title,
            isTitleHeld: isTitleHeld,
            meta: meta,
            ratings: ratings,
            descriptionText: plot,
            sceneURL: sceneURL,
            posterURL: posterURL,
            progressFraction: progressFraction,
            showsNotice: showsNotice,
            onImageUnavailable: onImageUnavailable,
            notice: { stateNotice() },
            actions: { buttonRow }
        )
        .frame(width: metrics.screen.width, height: metrics.stageHeight, alignment: .top)
        .background(DesignTokens.background(for: colorScheme))
        .modifier(TVDetailStageChrome(hasContentBelow: hasInfoSection))
        .overlay(alignment: .bottom) {
            entryGuide(metrics: metrics)
        }
        // Der Fokus beginnt auf dem Hauptknopf; mit Priorität gilt das auch bei der Rückkehr von unten.
        .defaultFocus($focusedControl, .primary, priority: .userInitiated)
        // Die Brücke leitet ihren Fokus sofort an „Abspielen“ weiter; sie wird nie sichtbar markiert.
        .onChange(of: focusedControl) { oldValue, newValue in
            if newValue == .entryGuide { focusedControl = .primary }
            // Der Fassungsknopf entfiel unter dem Fokus (Stempelwechsel): Der Fokus bleibt in der Knopfreihe (A4).
            if oldValue == .version, newValue == nil, version == nil { focusedControl = .primary }
        }
        .onChange(of: version == nil) { _, isGone in
            if isGone, focusedControl == .version { focusedControl = .primary }
        }
        // Aus den Reihen darunter trifft „nach oben" die Knopfreihe, egal wie weit rechts der Fokus steht.
        .focusSection()
    }

    /// **Eintrittsbrücke aus der Tab-Leiste** (Muster `TVHomeHeroStage.entryGuide`, B-862): Springt der Fokus
    /// aus der Tab-Leiste nach unten, entscheidet die Geometrie — gemessen im Fokusprotokoll (B-898 R6a) landete
    /// „Runter“ dabei auf dem Favoriten statt auf „Abspielen“. Die Brücke ist ein 2 pt hoher, unsichtbarer
    /// Fokusanker direkt über der Knopfreihe (das geometrisch nächste Ziel von der Tab-Leiste aus), fokussierbar
    /// nur, solange der Fokus außerhalb der Bühne liegt — so erreicht Hoch von „Abspielen“ die Tab-Leiste.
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

    @Environment(\.colorScheme) private var colorScheme

    /// Anteil des gespeicherten Fortsetzungspunkts für den Balken über der Knopfreihe.
    var progressFraction: Double? {
        guard let resumeSnapshot, resumeSnapshot.durationSeconds > 0 else { return nil }
        return min(max(resumeSnapshot.positionSeconds / resumeSnapshot.durationSeconds, 0), 1)
    }
}
