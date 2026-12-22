import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVPresentation

// MARK: - TVSeriesInfoModel

/// Wert-Struct für das Info-Blatt der Apple TV (B-533③ Task 4, Handoff 10a; B-898 R6c) — von `SeriesDetailScreen`
/// (Xtream), `M3USeriesDetailScreen` und seit R6a vom Film (`MovieDetailScreen`) aus bereits geladenen Werten
/// gebaut, KEIN eigener Netz-Abruf. Alle Anzeige-Felder außer `title` sind optional — fehlende Provider-/TMDB-Daten
/// blenden den jeweiligen Abschnitt im Blatt einfach aus (Prinzip B-474: Anreicherung ist Komfort, blockiert nie die
/// Anzeige).
struct TVSeriesInfoModel: Identifiable, Hashable {
    /// Ein Besetzungseintrag als eigener, schlanker Wert-Typ statt des Package-`CastMember`
    /// (dort nur `Equatable`, nicht `Hashable`) — `navigationDestination(item:)` verlangt
    /// `Hashable` auf dem GESAMTEN Modell; ein eigener Typ vermeidet eine nachträgliche
    /// `Hashable`-Erweiterung auf einen Package-Typ, den auch anderer Code nutzt.
    struct CastEntry: Hashable {
        let name: String
        let role: String?
        let imageURL: String?
    }

    let title: String
    /// Provider-Plot vor TMDB — der Aufrufer übergibt bereits das Ergebnis seiner bestehenden
    /// `normalized(...)`-Priorität, der Blatt priorisiert nicht erneut.
    let description: String?
    /// Spec-vollständig (Design-Spec Architektur-Abschnitt 10a listet „Rating" explizit als Feld des Wert-Structs),
    /// das Blatt zeigt aber bewusst keine Wertung: Sie steht in der Bühne.
    let rating: String?
    let startYear: Int?
    let seasonCount: Int?
    let episodeCount: Int?
    let ageRating: String?
    let genre: String?
    /// Nach Güte (B-902 PR 5c) — der Aufrufer liefert bereits `SeriesDetailDisplay.fields.cast`.
    let cast: [CastEntry]
    let director: String?
    let writers: [String]
    /// Serie oder Film (B-898 R6a): Der Film nutzt dasselbe Info-Blatt hinter „Details“. Voreinstellung
    /// Serie, damit die bestehenden Aufrufer unverändert bleiben.
    var kind: Kind = .series
    /// Laufzeit des Films in Minuten (nur `.film`); bei Serien immer `nil`.
    var runtimeMinutes: Int?

    enum Kind: Hashable {
        case series
        case film
    }

    var id: String { title }
}

// MARK: - TVSeriesInfoScreen

/// **Info-Blatt der Apple TV** hinter „Details“ (B-533③ Task 4; B-898 R6c, Plan R6 4.4) — für **Film und Serie**,
/// gepusht aus der Detailseite. Reine Anzeige aus bereits geladenen Werten (`TVSeriesInfoModel`): kein Netz-Abruf.
///
/// Aufbau auf dem Boden (kein Bild): Rand 80, Beginn 140 unter der Oberkante, Schriftrollen statt freier Größen.
/// Seitentitel „Über die Serie“ beziehungsweise „Über den Film“, darunter die Meta-Zeile wie in der Bühne (bei
/// Serien mit Staffel- und Folgenzahl, beim Film mit Laufzeit), die volle Beschreibung **absatzweise** als
/// `TVReadingBlock` (höchstens 860 breit, Muster B-789 und B-890), die Besetzung mit „Alle zeigen“ und „Regie · Drehbuch“.
///
/// **Fokus:** Beim Öffnen liegt der Fokus auf dem ersten Leseblock. Auf tvOS bewegt sich ein Scrollbereich nur, wenn
/// der Fokus wandert; jeder Leseblock (Beschreibung, „Regie · Drehbuch“) ist deshalb ein Fokusziel, und ein langer Text
/// bleibt bis zum Ende erreichbar. Fehlt die Beschreibung, beginnt der Fokus bei der Besetzung. **Nur wenn beides und
/// „Regie · Drehbuch“ fehlen**, steht das unsichtbare 1 × 1-Fokusziel (`anchor`): Eine Seite ohne Fokusziel ließe
/// „Menü“ die App verlassen (B-526-Klasse).
///
/// **VoiceOver:** Seitentitel (Überschrift), Meta (ein Element), Beschreibung blockweise, Besetzung, „Regie · Drehbuch“ —
/// die Lese-Reihenfolge der Ansicht; der „‹ Titel“-Kontext wird ohne Pfeil vorgelesen.
struct TVSeriesInfoScreen: View {
    let model: TVSeriesInfoModel

    @State private var isCastExpanded = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedControl: FocusTarget?

    /// Fokusziele des Blatts. Der Fokus beginnt auf dem ersten Leseblock, sonst bei der ersten Besetzungskachel,
    /// sonst auf „Regie · Drehbuch“, sonst auf dem unsichtbaren Anker.
    enum FocusTarget: Hashable {
        case block(Int)
        case cast(Int)
        case crew
        case anchor
    }

    private static var grid: GridMetrics { GridMetrics(windowWidth: 0, isTV: true) }
    /// Beginn unter der Bildschirmoberkante: sicherer Rand oben (60) plus ein Rollenabstand (80) = 140, wie das
    /// Plakat der Bühne.
    private static var topInset: CGFloat { grid.verticalMargin + Spacing.s80 }
    private static var castDiameter: CGFloat { ControlMetrics.tv.castCircle }
    /// Gesamtzahl sichtbarer Kacheln im EINGEKLAPPTEN Zustand (echte Cast-Mitglieder + die
    /// „+n Alle zeigen"-Kachel, falls mehr Mitglieder vorliegen als hier Platz haben).
    static let collapsedVisibleTileCount = 6
    /// Streifen (8) plus Abstand (20) aus `TVReadingBlock` — so weit rückt der Block nach links, damit der Text
    /// bündig mit Titel und Besetzung steht und der Streifen in den Seitenrand hängt.
    private static var readingBlockLeadingInset: CGFloat { Spacing.s8 + Spacing.s20 }
    /// Streifen und Einzug rechts: Text 860 plus beide Einzüge ergeben die Blockbreite.
    private static var readingBlockWidth: CGFloat {
        grid.readableTextWidth + readingBlockLeadingInset + Spacing.s20
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.grid.stageToFirstSection) {
                header
                descriptionSection
                castSection
                footnote
                emptyFocusAnchor
            }
            .padding(.horizontal, Self.grid.margin)
            .padding(.top, Self.topInset)
            .padding(.bottom, Spacing.s80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
        .defaultFocus($focusedControl, defaultTarget)
        // Der native Titel bliebe beim Scrollen als große graue Zeile über dem Text stehen (Sichtprobe R6c); der
        // Titel steht im Kopf des Blatts, die Rücksprungziele der Navigation tragen ihn weiter.
        .navigationTitle("")
        .ignoresSafeArea(edges: .top)
    }

    /// Wohin der Fokus beim Öffnen geht (siehe Typ-Doku).
    private var defaultTarget: FocusTarget {
        if !descriptionBlocks.isEmpty { return .block(0) }
        if !model.cast.isEmpty { return .cast(0) }
        if hasCrew { return .crew }
        return .anchor
    }
}

// MARK: - Kopf

private extension TVSeriesInfoScreen {
    var header: some View {
        VStack(alignment: .leading, spacing: Self.grid.headerBlocks) {
            VStack(alignment: .leading, spacing: Self.grid.textLines) {
                Text(verbatim: "‹ \(model.title)")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .lineLimit(1)
                    // Ohne Pfeil vorgelesen: So weiß VoiceOver, zu welchem Titel das Blatt gehört.
                    .accessibilityLabel(Text(verbatim: model.title))
                Text(model.kind == .film ? "Über den Film" : "Über die Serie")
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
            }
            // Dieselbe Meta-Zeile wie in der Bühne; sie reserviert ihre Höhe auch ohne Angaben nicht (hier springt
            // nichts), also steht sie nur mit Angaben.
            if metaContent.hasAny {
                DetailMetaRow(content: metaContent, lineHeight: TVHomeStageMetrics.metaHeight)
                    .frame(width: Self.grid.readableTextWidth, alignment: .leading)
            }
        }
    }

    var metaContent: DetailMetaRow.Content {
        DetailMetaRow.Content(
            year: model.startYear,
            runtimeMinutes: model.kind == .film ? model.runtimeMinutes : nil,
            ageRating: model.ageRating, genre: model.genre,
            seasonsText: model.kind == .series ? seasonEpisodeText : nil
        )
    }

    /// „2 Staffeln · 120 Folgen“ — nur vorhandene Teile; bei Serien an der Stelle der Filmlaufzeit.
    var seasonEpisodeText: String? {
        switch (model.seasonCount, model.episodeCount) {
        case let (season?, episode?):
            return "\(CountedText.seasons(season)) · \(CountedText.episodes(episode))"
        case let (season?, nil):
            return CountedText.seasons(season)
        case let (nil, episode?):
            return CountedText.episodes(episode)
        default:
            return nil
        }
    }
}

// MARK: - Beschreibung

private extension TVSeriesInfoScreen {
    /// Die Beschreibung als Leseblöcke (Absätze; ein sehr langer Absatz wird an Satzgrenzen geteilt, damit kein Block
    /// höher wird als der Bildschirm — dieselbe Zerlegung wie die Sendungsbeschreibung, B-890).
    var descriptionBlocks: [String] {
        guard let description = model.description else { return [] }
        return ProgrammeDescriptionBlocks.split(description)
    }

    @ViewBuilder
    var descriptionSection: some View {
        let blocks = descriptionBlocks
        if !blocks.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                    TVReadingBlock(colorScheme: colorScheme) {
                        Text(verbatim: block)
                            .font(TextRole.description.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .focused($focusedControl, equals: .block(index))
                }
            }
            .frame(maxWidth: Self.readingBlockWidth, alignment: .leading)
            .padding(.leading, -Self.readingBlockLeadingInset)
            // Eigene Fokus-Sektion: Die Richtungstaste wandert innerhalb des Textes und springt nicht quer heraus.
            .focusSection()
        }
    }
}

// MARK: - Besetzung („Alle zeigen" klappt inline auf)

private extension TVSeriesInfoScreen {
    @ViewBuilder
    var castSection: some View {
        if !model.cast.isEmpty {
            VStack(alignment: .leading, spacing: Self.grid.rowTitleToCards) {
                Text("Besetzung")
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                castRow
            }
        }
    }

    /// Eingeklappt: feste Reihe (echte Mitglieder + „+n"-Kachel). Aufgeklappt (State-Toggle, KEIN neuer Screen): ALLE
    /// Mitglieder über `DetailFlowLayout` umbrechend, da mehr als eine Zeile passt.
    @ViewBuilder
    var castRow: some View {
        if isCastExpanded || !isCastOverflowing {
            DetailFlowLayout(spacing: Self.grid.columnGap) {
                ForEach(Array(model.cast.enumerated()), id: \.offset) { index, member in
                    castTile(member, index: index)
                }
            }
            .focusSection()
        } else {
            HStack(alignment: .top, spacing: Self.grid.columnGap) {
                ForEach(Array(collapsedCast.enumerated()), id: \.offset) { index, member in
                    castTile(member, index: index)
                }
                showAllTile
            }
            .focusSection()
        }
    }

    var isCastOverflowing: Bool {
        model.cast.count > Self.collapsedVisibleTileCount
    }

    var collapsedCast: [TVSeriesInfoModel.CastEntry] {
        Array(model.cast.prefix(Self.collapsedVisibleTileCount - 1))
    }

    var remainingCastCount: Int {
        model.cast.count - collapsedCast.count
    }

    /// Eine Besetzungskachel: `CastCircle` mit Fokusring ums Bild (die Kachel löst nichts aus, deshalb keine
    /// Vergrößerung und kein `Button`). Jede Kachel trägt ihr eigenes Fokusziel; das erste ist der Startfokus, wenn
    /// keine Beschreibung da ist. Ein ausgeklapptes „Alle zeigen“ behält die Indizes: `collapsedCast` ist ein Präfix.
    func castTile(_ member: TVSeriesInfoModel.CastEntry, index: Int) -> some View {
        CastCircle(
            name: member.name, imageURL: member.imageURL.flatMap(URL.init(string:)), role: member.role,
            diameter: Self.castDiameter
        )
        .overlay(alignment: .top) {
            Color.clear
                .frame(width: Self.castDiameter, height: Self.castDiameter)
                .iptvTvFocusRing(Circle(), isFocused: focusedControl == .cast(index), scheme: colorScheme)
        }
        .focusable()
        .focused($focusedControl, equals: .cast(index))
    }

    var showAllTile: some View {
        Button(action: expandCast) {
            VStack(spacing: Self.grid.cardToCardText) {
                Circle()
                    .fill(DesignTokens.elevatedBackground(for: colorScheme))
                    .frame(width: Self.castDiameter, height: Self.castDiameter)
                    .overlay {
                        Text("+\(remainingCastCount.formatted())")
                            .font(TextRole.rowTitle.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    }
                Text("Alle zeigen")
                    .font(TextRole.mini.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent(for: colorScheme))
                    .lineLimit(1)
            }
            .frame(width: Self.castDiameter + Spacing.s24)
        }
        .buttonStyle(.iptvTvFocus)
        .accessibilityLabel(Text(CountedText.showAllCast(model.cast.count)))
    }

    func expandCast() {
        guard !reduceMotion else {
            isCastExpanded = true
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) { isCastExpanded = true }
    }
}

// MARK: - Regie, Drehbuch, Fokus-Anker

private extension TVSeriesInfoScreen {
    /// „Regie … · Drehbuch …“ als Leseblock, dieselbe `CrewLine` wie unter der Bühne (Nutzerentscheid 2026-11-24;
    /// ersetzt das ungenaue „Erstellt von …“, das Regie und Drehbuch ohne Unterscheidung aneinanderhängte). Ohne
    /// Fokusziel bliebe die Zeile unter der Besetzung außerhalb des sichtbaren Bereichs. Einen Quellenhinweis gibt es
    /// hier nicht (B-902 PR 7).
    @ViewBuilder
    var footnote: some View {
        if hasCrew {
            TVReadingBlock(colorScheme: colorScheme) {
                CrewLine(director: model.director, writers: model.writers, font: TextRole.description.font)
            }
            .focused($focusedControl, equals: .crew)
            .frame(maxWidth: Self.readingBlockWidth, alignment: .leading)
            .padding(.leading, -Self.readingBlockLeadingInset)
        }
    }

    var hasCrew: Bool {
        DetailStageContent.hasCrew(director: model.director, writers: model.writers)
    }

    /// Fokus-Anker für den Sonderfall ohne Beschreibung, ohne Besetzung und ohne „Regie · Drehbuch“ (B-529-Muster analog
    /// `PlayerScreen.swift`s unsichtbarer `Color.clear.focusable()`-Ebene): Ohne ihn hätte das Blatt GAR KEIN
    /// fokussierbares Element, der Fokus beträte die Seite nie, und „Menü“ verließe die App statt zurückzugehen.
    /// Nur dann gebaut, wenn wirklich nichts anderes ein Fokusziel ist; als VStack-Kind (kein Overlay) innerhalb der
    /// ScrollView, null Größe, rein dekorativ (`accessibilityHidden`).
    @ViewBuilder
    var emptyFocusAnchor: some View {
        if descriptionBlocks.isEmpty, model.cast.isEmpty, !hasCrew {
            Color.clear
                // raster-ausnahme: unsichtbares Fokusziel, kein Layoutmaß
                .frame(width: 1, height: 1)
                .focusable()
                .focused($focusedControl, equals: .anchor)
                .accessibilityHidden(true)
        }
    }
}
