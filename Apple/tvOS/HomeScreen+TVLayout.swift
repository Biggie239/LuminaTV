import SwiftUI
import IPTVModels
import IPTVDesignSystem
import IPTVSync
import IPTVMetadata

/// tvOS-Gesamtaufbau des Start-Tabs (B-533 ①, Handoff-Design 8a) — löst den bisherigen
/// HeroBannerView-Slideshow-Aufbau NUR auf tvOS ab; `HomeScreen.contentStack` verzweigt per
/// `#if os(tvOS)` hierher. iOS/iPadOS bleiben beim bestehenden `contentStack`-Pfad byte-identisch
/// (Produktentscheid).
///
/// Reine View-Ebene (B-533-Kernentscheidung): die Hero-Bühne ist bereits durch `TVHomeHeroStage`
/// ersetzt (Task 1), die Weiterschauen-Rail rendert seit Task 2 `TVContinueWatchingCard`-
/// Landscape-Karten (`tvContinueWatchingRail`). Seit Task 3 rendern auch Favoriten/Entdecken über
/// einen eigenen tvOS-Aufbau (`tvPosterRail`, Poster 186×279 aus `HomeLayoutMetrics`) statt über
/// den geteilten `railStrip(for:)`/`ContentRailStrip`-Pfad — dessen Rail-Überschrift bleibt fest
/// bei 19/700 ohne Untertitel-Zeile (`ContentRailStrip.swift`, außerhalb des Task-3-Datei-Scopes),
/// das Handoff verlangt aber 30/700 + Quellen-Kategorie-Untertitel (`TVRailHeaderView`). Karten
/// bleiben über `ContentPosterCard` (IPTVDesignSystem) DIREKT verdrahtet — mit denselben Parametern,
/// die `railStrip(for:)` bisher an `ContentRailStrip` durchreichte (B-445-Titel-Fallback, kein
/// Live-Badge, kein Kontextmenü). Daten-/Lade-Logik (`railData`, `rebuildRails`, `makeHeroSlides`)
/// bleibt vollständig unverändert und plattformübergreifend geteilt (B-472/B-481-Performance-
/// Grenze: Body liest nur `railData`).
extension HomeContent {
    /// B-898 R4: Mindesthöhe der Reihenüberschrift. Seit B-965 ist die Überschrift reiner Text; die
    /// Höhe bleibt, damit Reihenabstände und das Vorwärmen (`sourceSwitchRailStride`) unverändert sind.
    static var railHeaderMinHeight: CGFloat { ControlMetrics.tv.minTarget.height }
    /// B-839 (Nutzerentscheid 2026-10-29): Die Bühne füllt die sichtbare Scroll-Höhe ganz. Die
    /// Weiterschauen-Rail lugt nicht mehr herein (zuvor `railPeekReveal` = 120 pt, B-594); sie
    /// erscheint erst, wenn die Nutzerin nach unten navigiert. Der Hinweis „darunter geht es
    /// weiter" ist stattdessen der Pfeil am Bühnenfuß (`TVHomeStageChrome`).
    ///
    /// Bewusst aus der Viewport-Höhe berechnet statt als feste Zahl, damit die Bühne auf
    /// abweichenden Sicherheitsrändern bildschirmfüllend bleibt. Der Wert hängt ausdrücklich NICHT
    /// am Slide-Inhalt — sonst verschöbe sich beim Bildwechsel alles darunter (s. `TVHomeHeroStage`).
    /// Ohne Rails (Entdecken-Rails einzeln abschaltbar, keine Favoriten) steht die Bühne allein und
    /// füllt den Schirm ebenso — dort gibt es nichts, was hereinlugen könnte.
    static func stageHeight(for context: HomeContentLayoutContext) -> CGFloat {
        max(context.heroViewportHeight, TVHomeStageMetrics.minimumStageHeight)
    }

    @ViewBuilder
    func tvContentStack(context: HomeContentLayoutContext) -> some View {
        let shown = shownRailData
        let heroSlides = adoptingDetailTitles(shown.heroSlides)
        let rails = shown.allRails
        // Dieselben Werte füttern Modell *und* Modifier. Sonst kann `bands` eine andere
        // Schnitt beschreiben als die View setzt, und der geometrische Trap aus B-804 kehrt
        // grün zurück. Seit B-965 ist jede Reihe genau ein Band (ihre Poster samt der
        // „Alle anzeigen“-Kachel); die Überschrift ist kein Fokusziel mehr.
        let focusBands = HomeScreenFocusNavigation.bands(
            hasHero: !heroSlides.isEmpty,
            railCount: rails.count,
            hasCustomize: !sources.isEmpty
        )
        VStack(spacing: 0) {
            tvHeroSection(
                heroSlides: heroSlides,
                context: context,
                hasRails: !rails.isEmpty,
                heroIsFocusBand: focusBands.contains(.hero)
            )
            // B-918: Dieselbe Regel wie auf iOS — erst über Reihen, die Entdecken schon kennen.
            if shown.showsCatalogEmptyState {
                catalogEmptyState
                    .onAppear(perform: logCatalogEmptyStateShown)
            }
            // Handoff-Abstände (Task 3): zwischen den Rails ~40 pt — je EIGENER Top-Abstand statt
            // eines gemeinsamen VStack-`spacing`-Werts, weil die ERSTE Rail einen eigenen Abstand
            // zur Bühne braucht.
            //
            // B-594: Der Bühnen-Abstand ist von 70 auf 24 pt gefallen (Produktentscheid). Zusammen
            // mit der Vollbild-Bühne verschwindet damit die leere Fläche, die zwischen CTA-Reihe
            // und Weiterschauen-Rail stand.
            ForEach(Array(rails.enumerated()), id: \.element.id) { index, rail in
                // B-898 R4: Bühne zu erster Reihe und Reihe zu nächster Reihe: je 64 (Raster, `GridMetrics`).
                let topSpacing = index == 0
                    ? layoutMetrics.grid.stageToFirstSection : layoutMetrics.grid.rowToNextRowTitle
                let railIsFocusBand = focusBands.contains(.railPosters(index))
                if rail.id == HomeRail.continueRailID {
                    tvContinueWatchingRail(
                        rail: rail,
                        leadingInset: context.railLeadingInset,
                        trailingInset: context.railTrailingInset,
                        topSpacing: topSpacing,
                        isFocusBand: railIsFocusBand
                    )
                } else {
                    tvPosterRail(
                        rail: rail,
                        leadingInset: context.railLeadingInset,
                        trailingInset: context.railTrailingInset,
                        topSpacing: topSpacing,
                        isFocusBand: railIsFocusBand
                    )
                }
            }
            // B-786 Teil 2: Der Weg zu den Bereichs-Schaltern steht am Ende der Seite — und bleibt
            // gerade dann erreichbar, wenn alles ausgeblendet ist. Auf der Apple TV ist er die
            // letzte Fokus-Station; von dort geht es mit „nach oben" zurück in die Reihen.
            if !sources.isEmpty {
                TVHomeCustomizeButton(horizontalInset: context.railLeadingInset, isShowingSheet: customizeSheetBinding)
                    .homeFocusBand(if: focusBands.contains(.customize))
            }
        }
        .padding(.bottom, context.bottomInset)
    }

    // MARK: - Bühne (Task 1, aus `tvContentStack` ausgelagert)

    /// Hero-Bühne + darüberliegender Header — aus `tvContentStack` ausgelagert (swiftlint
    /// `function_body_length`, inzwischen zwei zusätzliche Parameter an `TVHomeHeroStage`).
    /// Verhalten unverändert: bei leeren Slides bleibt nur der Header (`isOverHero: false`).
    @ViewBuilder
    private func tvHeroSection(
        heroSlides: [HeroSlide],
        context: HomeContentLayoutContext,
        hasRails: Bool,
        heroIsFocusBand: Bool
    ) -> some View {
        if !heroSlides.isEmpty {
            ZStack(alignment: .top) {
                // Die Startseite zeigt weiterhin nur den aktiven Platz — sie greift ihn aus
                // der Menge heraus, die der Container seit B-800 durchreicht.
                HomeHeroSlideshow(slides: heroSlides) { stage in
                    let store = artworkLoaderProvider.sharedArtworkStore
                    let slide = drawnSlide(stage.activeSlide) {
                        tvStageMetrics(for: context).imageRequest(for: $0, isUnavailable: store.isPosterUnavailable) != nil
                    }
                    // B-898 R4: Die Bühne füllt den Schirm; Text und Knopfreihe stehen im Auslauf an
                    // derselben Randlinie wie die Rails (`context.railLeadingInset` = sichere Ränder).
                    // Alle Maße kommen aus `TVHomeStageMetrics` — dieselbe Rechnung bestellt auch das
                    // Vorwärmen (`tvStageMetrics`).
                    TVHomeHeroStage(
                        slide: slide,
                        metrics: tvStageMetrics(for: context),
                        onPlay: { resumePolicy in playHeroSlide(slide, resumePolicy: resumePolicy, hold: stage.hold) },
                        onDetails: { openHeroSlideDetails(slide) },
                        slideIndex: stage.activeIndex,
                        slideCount: stage.slides.count,
                        // Randblättern und VoiceOver-Verstellaktion: derselbe Sprung wie in der
                        // Slideshow (Standzeit beginnt von vorn), zyklisch.
                        onPage: { direction in
                            guard let destination = HeroPageNavigation.destinationIndex(
                                currentIndex: stage.activeIndex, itemCount: stage.slides.count,
                                direction: direction
                            ) else { return }
                            stage.jump(destination)
                        },
                        // B-889-Rückfall: totes Bühnenbild → nächstes Bild der Kette (Store ist beobachtet).
                        isImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.isPosterUnavailable($0) },
                        onImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.markPosterUnavailable($0, kind: $1) }
                    )
                    // Eine andere Folie auf der Bühne beendet den Serien-Auftrag der bisherigen (B-979 PR 3).
                    .onChange(of: slide.id) { _, id in stageSeriesPlayer.slideShown(id) }
                }
                HomeBrandHeader(
                    // B-898 R4: Auch im Modus „Plakat“ läuft ein Bild (die weiche Fassung) vollflächig
                    // unter der Wortmarke; der Kopfschatten liegt immer darüber.
                    isOverHero: true,
                    horizontalInset: context.headerHorizontalInset
                )
                .padding(.top, context.headerTopInset)
            }
            // B-839/B-862: Pfeil „darunter geht es weiter" (nur solange Rails folgen) und Scroll-Anker
            // aus EINER Messung: Die Bühne bleibt oben, solange der Fokus in ihr liegt, und kehrt der
            // Fokus aus den Reihen zurück, scrollt die Seite ganz nach oben. Unbedingt angehängt.
            .modifier(TVHomeStageChrome(hasRails: hasRails))
            // Ein Band für die ganze Bühne: Aus einer weit rechts liegenden Poster-Karte muss
            // Hoch die CTAs treffen, obwohl die links sitzen. Links/Rechts wechselt innerhalb der
            // Bühne zwischen den zwei Knöpfen; am Rand blättern die Knöpfe selbst (B-804, B-898 R4).
            .homeFocusBand(if: heroIsFocusBand)
        } else {
            HomeBrandHeader(
                isOverHero: false,
                horizontalInset: context.headerHorizontalInset
            )
            .padding(.top, context.headerTopInset)
            .padding(.bottom, Spacing.s16)
        }
    }

    // MARK: - Weiterschauen-Rail (Task 2, Landscape-Karten)

    /// „Weiterschauen" als Landscape-Karten (B-533 ①, Handoff 8a) — löst NUR diese Rail vom
    /// bisherigen `railStrip(for:)`/`ContentRailStrip`-Portrait-Pfad ab; alle übrigen Rails nutzen
    /// seit Task 3 `tvPosterRail` (s. u.), ebenfalls ohne `ContentRailStrip`. `topSpacing` kommt
    /// vom Aufrufer (`tvContentStack`): Handoff-Abstand Bühne→erste Rail ~70 pt, zwischen Rails
    /// ~40 pt — dieselbe Logik gilt für alle Rail-Arten, deshalb kein hartkodierter Wert mehr hier.
    @ViewBuilder
    private func tvContinueWatchingRail(
        rail: HomeRail,
        leadingInset: CGFloat,
        trailingInset: CGFloat,
        topSpacing: CGFloat,
        isFocusBand: Bool
    ) -> some View {
        let onSeeAll = seeAllAction(for: rail.header)
        let labelParts = rail.labelParts
        VStack(alignment: .leading, spacing: layoutMetrics.grid.rowTitleToCards) {
            TVRailHeaderView(parts: labelParts)
                .padding(.leading, leadingInset - Spacing.s16)
                .padding(.trailing, trailingInset)
            ScrollView(.horizontal, showsIndicators: false) {
                TVRemovalFocus(ids: rail.cards.map(\.id)) { focused, willRemove in
                    HStack(alignment: .top, spacing: layoutMetrics.grid.columnGap) {
                        ForEach(rail.cards) { card in
                            TVContinueWatchingCard(
                                card: card,
                                onSelect: { select(card) },
                                onRemove: {
                                    hideFromContinueWatching(card, onFailure: willRemove(card.id))
                                }
                            )
                            .focused(focused, equals: card.id)
                        }
                        // B-965: Die Reihenübersicht steht als letzte Kachel in der Reihe.
                        if let onSeeAll {
                            RailSeeAllTile(
                                title: labelParts.title,
                                subtitle: labelParts.subtitle,
                                size: TVContinueWatchingCard.cardSize,
                                onSelect: onSeeAll
                            )
                        }
                    }
                }
                .id(activeSourceID)
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
                .padding(.vertical, Spacing.focusRing)
            }
            .homeFocusBand(if: isFocusBand)
        }
        .padding(.top, topSpacing)
    }

    // MARK: - Favoriten-/Entdecken-Rail (Task 3, Poster im 8a-Raster)

    /// Favoriten + Entdecken (B-533 ①, Task 3): Poster aus `layoutMetrics` (tvOS-Zweig,
    /// `HomeHeroSlideshow.swift`; B-898 R2: 208×312 nach dem Raster), Abstand = Spaltenabstand des Rasters wie die Weiterschauen-Rail. `ContentPosterCard`
    /// (IPTVDesignSystem) direkt statt über `ContentRailStrip` — dieselben Parameter, die
    /// `railStrip(for:)` (`HomeScreen.swift`) bisher für Favoriten/Entdecken an `ContentRailStrip`
    /// durchreichte: `showsTitleOverlay: false` entspricht dessen `hidesCardTitle: true`
    /// (B-445-Titel-Fallback bleibt unverändert — nur bei echtem Artwork verschwindet der Titel),
    /// kein Live-Badge (Default `isLive: false`, wie zuvor `showsLiveBadge` unbesetzt), keine
    /// Bildunterschrift/kein Kontextmenü (wie bisher nur bei Favoriten/Entdecken, unverändert zu
    /// `HomeCard.caption == nil` für diese Rails). Reihenfolge/Kartenmenge unverändert aus
    /// `railData` (kein neuer Join/Poster-Read, B-472/B-481).
    @ViewBuilder
    private func tvPosterRail(
        rail: HomeRail,
        leadingInset: CGFloat,
        trailingInset: CGFloat,
        topSpacing: CGFloat,
        isFocusBand: Bool
    ) -> some View {
        let onSeeAll = seeAllAction(for: rail.header)
        let labelParts = rail.labelParts
        VStack(alignment: .leading, spacing: layoutMetrics.grid.rowTitleToCards) {
            TVRailHeaderView(parts: labelParts)
                .padding(.leading, leadingInset - Spacing.s16)
                .padding(.trailing, trailingInset)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: layoutMetrics.grid.columnGap) {
                    ForEach(rail.cards) { card in
                        ContentPosterCard(
                            item: card.item,
                            width: layoutMetrics.railCardWidth,
                            height: layoutMetrics.railCardHeight,
                            // B-602: Weiterschauen bleibt ohne „NEU" (dort geht es ums Fortsetzen,
                            // nicht um Neuheit) — es hat auf tvOS eine EIGENE Reihen-Funktion
                            // (`tvContinueWatchingRail`), die den Parameter gar nicht setzt. Hier
                            // läuft also nur, was auch eine Markierung tragen soll.
                            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: card.target.newBadgeDate),
                            showsTitleOverlay: false,
                            // Nutzerentscheid 2026-09-05: Das Wertungs-Abzeichen aus B-783 trägt
                            // JEDE Karte, auf der eine Wertung vorliegt — auf iPhone wie Apple TV.
                            // Bis hierher reichte der tvOS-Startseitenpfad `ratingText` fuer keine
                            // einzige Karte durch, obwohl `HomeCard` den Wert laengst traegt und
                            // die Karte ihn plattformunabhaengig zeichnet; iOS setzte ihn seit
                            // B-783. Weiterschauen bleibt bewusst ausgenommen (B-783) und laeuft
                            // auf tvOS ohnehin ueber `tvContinueWatchingRail`, nicht hier.
                            ratingText: card.ratingText,
                            // B-780 PR 3: Rangziffer der Trend-Reihen, `nil` für alle übrigen Karten.
                            rankText: card.rank.map(String.init),
                            onSelect: { select(card) },
                            onPosterUnavailable: { railPosterFailed($0, kind: $1, card: card, railID: rail.id) }
                        )
                    }
                    // B-965: Die Reihenübersicht steht als letzte Kachel in der Reihe. Trend-Reihen
                    // haben keine Übersicht (`header == nil`) und bekommen deshalb keine Kachel.
                    if let onSeeAll {
                        RailSeeAllTile(
                            title: labelParts.title,
                            subtitle: labelParts.subtitle,
                            size: CGSize(width: layoutMetrics.railCardWidth, height: layoutMetrics.railCardHeight),
                            onSelect: onSeeAll
                        )
                    }
                }
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
                .padding(.vertical, Spacing.focusRing)
            }
            .homeFocusBand(if: isFocusBand)
        }
        .padding(.top, topSpacing)
    }
}

// MARK: - Rail-Überschrift (Task 3)

/// tvOS-Rail-Überschrift im 8a-Raster: 30/700-Titel + optionaler Quellen-Kategorie-Untertitel
/// 25 (Sekundärfarbe). Seit B-965 (Nutzerentscheid 2026-12-11) reiner Text ohne Fokus und ohne
/// Chevron, wie in der Apple-TV-App: Der Fokus springt zwischen den Postern der Reihen, die
/// Reihenübersicht öffnet die „Alle anzeigen“-Kachel am Reihenende (`RailSeeAllTile`).
/// Eigenständiger View-Typ statt Methode auf `HomeContent`: `@Environment(\.colorScheme)` braucht
/// eine gespeicherte Property auf einem View-Typ.
private struct TVRailHeaderView: View {
    /// Überschrift der Reihe (`HomeRail.labelParts`). Entdecken-Labels tragen die Quell-Kategorie
    /// bereits als „<Titel> · <Kategorie>" (`HomeScreen+Discover.swift: loadDiscoverSection`) —
    /// `RailLabelParts` trennt das Paar in Titelzeile + Untertitel. Weiterschauen/Favoriten
    /// enthalten kein „ · " und liefern reinen Titel ohne Untertitel.
    let parts: RailLabelParts

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text(parts.title)
                .font(TextRole.rowTitle.font)
                .foregroundStyle(.primary)
            if let subtitle = parts.subtitle {
                Text(subtitle)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .padding(.horizontal, Spacing.s16)
        .padding(.vertical, Spacing.s12)
        .frame(minHeight: HomeContent.railHeaderMinHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// **„Startseite anpassen" auf der Apple TV** (B-786 Teil 2).
///
/// Eigene View statt Methode auf `HomeContent`: Sie hält ihren Blatt-Zustand selbst, damit der
/// ohnehin randvolle `HomeContent`-Body keine weitere `@State`-Zeile bekommt. Begründung für den
/// Ort — Startseite statt Einstellungen — an `HomeCustomizeButton` (iOS).
///
/// `fullScreenCover` statt `sheet`: Auf tvOS ist ein Blatt kein Kartenstapel, sondern eine eigene
/// Fläche; die Vollbild-Variante ist dort das erwartete Muster und lässt den Fokus sauber
/// hineinlaufen.
struct TVHomeCustomizeButton: View {
    let horizontalInset: CGFloat
    /// Der Blatt-Zustand gehört der Startseite (B-979 PR 3), siehe `HomeCustomizeButton`.
    @Binding var isShowingSheet: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            isShowingSheet = true
        } label: {
            Label("Startseite anpassen", systemImage: "slider.horizontal.3")
                .font(TextRole.lineTitle.font)
                .padding(.horizontal, Spacing.s32)
                .padding(.vertical, Spacing.s24)
        }
        .leinwandFocusableButtonStyle()
        .padding(.leading, horizontalInset)
        .padding(.top, Spacing.s64)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint(Text("Legt fest, welche Bereiche die Startseite zeigt."))
        .fullScreenCover(isPresented: $isShowingSheet) {
            TVHomeSectionVisibilityScreen()
        }
    }
}

/// Das Blatt „Startseite anpassen" im tvOS-Fokusmodell (B-786 Teil 2).
/// Inhaltlich deckungsgleich mit `HomeSectionVisibilitySheet` auf iOS.
struct TVHomeSectionVisibilityScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// Macht die Schalter reaktiv — der Speicher ist die einzige Wahrheit (Bauform aus B-786).
    @AppStorage(HomeSectionVisibility.revisionKey) private var revision = 0
    /// B-877: Zeilen, deren Art ausgeblendet ist, erscheinen abgeblendet.
    @AppStorage(ContentSectionVisibility.revisionKey) private var contentRevision = 0
    /// B-902 PR 6: Die Trend-Zeilen gehören ab Werk dazu (TMDB ist an, kein Opt-in mehr).
    private var offeredSections: [HomeSection] { HomeSectionLabel.offeredSections }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                Text("Startseite anpassen")
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)

                VStack(spacing: Spacing.s20) {
                    ForEach(offeredSections, id: \.self) { section in
                        row(for: section)
                    }
                }

                // B-797: wortgleich mit dem iOS-Fußtext (`HomeSectionVisibilitySheet`) — der
                // Schalter erlaubt eine Reihe, er füllt sie nicht. Ein einzelner Literal, weil
                // eine `+`-Verkettung die nicht-lokalisierende `Text`-Überladung wählt (dieselbe
                // Korrektur wie auf iOS).
                // swiftlint:disable:next line_length
                Text("Die Reihen „Filme entdecken\" und „Serien entdecken\" zeigen die Kategorien, die du in den Einstellungen bei der Quelle wählst. Ohne gewählte Kategorie bleiben sie leer, auch wenn sie hier eingeschaltet sind.")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))

                // B-801 (Gerätefoto 2026-09-06): Der Knopf trug ein nacktes Text-Label ohne
                // eigenen Innenabstand. Der Fokusring aus `IPTVTvFocusButtonStyle` liegt genau
                // auf dem Rand des Labels — er legte sich damit direkt auf die Buchstaben und
                // schnitt das F und das g an. Die Reparatur gehört an die Aufrufstelle: Der Ring
                // folgt bewusst dem Label, ein Zwangs-Innenabstand im Stil würde jede Karte und
                // jede Zeile der App verschieben. Fläche, Maße und Kapselring sind die schon
                // vorhandene Sekundär-Pille aus `TVAddSourceResultScreen` — dort trägt derselbe
                // „Fertig" bereits genau diese Form.
                Button { dismiss() } label: {
                    Text("Fertig")
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .padding(.horizontal, Spacing.s40)
                        .padding(.vertical, Spacing.s20)
                        .background(DesignTokens.elevatedBackground(for: colorScheme), in: Capsule())
                }
                .leinwandFocusableCapsuleButtonStyle()
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
    }

    private func row(for section: HomeSection) -> some View {
        _ = revision  // macht die Ableitung reaktiv
        _ = contentRevision
        return Group {
            if HomeSectionLabel.isHiddenByContentSection(section) {
                // B-877: Die Art ist ausgeblendet — die Zeile ist nicht schaltbar.
                TVHiddenSectionRow(section: section)
            } else {
                editableRow(for: section)
            }
        }
    }

    private func editableRow(for section: HomeSection) -> some View {
        let isVisible = HomeSectionVisibility.isVisible(section)
        return Button {
            HomeSectionVisibility.setVisible(!isVisible, for: section)
        } label: {
            HStack(spacing: Spacing.s16) {
                Text(HomeSectionLabel.title(for: section))
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: Spacing.s12)
                // Zustand nie nur über Farbe (A11y): Der Haken rechts ist das Zeichen, neutral in Text
                // primär (E8, N6). Der Platz bleibt auch ohne Haken reserviert, damit die Zeilen nicht springen.
                Image(systemName: "checkmark")
                    .font(TextRole.lineTitle.font.weight(.bold))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .opacity(isVisible ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.surface)
            )
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(HomeSectionLabel.title(for: section)))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isVisible ? Text("Ein") : Text("Aus"))
    }
}

/// **Rahmen der Startseiten-Bühne** (B-839, B-862, Nutzerentscheid 2026-10-29/2026-11-04): Pfeil
/// „darunter geht es weiter" und Scroll-Anker, beide aus EINER `minY`-Messung.
///
/// Die Bühne füllt den Schirm ganz; die Reihen liegen darunter außer Sicht. Der Pfeil selbst ist
/// `TVStageScrollArrow` (geteilt mit den Detailbühnen). Der Anker (`TVStageScrollAnchor`, ebenfalls
/// geteilt) nimmt `heroContainsFocus` als Fokus-Signal: Solange der Fokus in der Bühne liegt,
/// bleibt sie oben (tvOS rückt die Seite sonst hoch, sobald die Knopfreihe am Bühnenfuß den Fokus
/// bekommt), und kehrt er aus den Reihen zurück, scrollt die Seite ganz nach oben.
///
/// Bewusst ohne `if`-Zweig um `content`: Ein Wechsel von `hasRails` (alle Rails im Anpassen-Blatt
/// aus- oder eingeblendet) darf die Bühne nicht neu aufbauen — sonst verlöre die Slideshow Index,
/// Timer und Fokus. Gesteuert wird nur die Deckkraft des Pfeils.
private struct TVHomeStageChrome: ViewModifier {
    let hasRails: Bool

    private static let anchorID = "home.stage.scrollTop"
    @FocusedValue(\.heroContainsFocus) private var heroContainsFocus
    @State private var isAtTop = true

    func body(content: Content) -> some View {
        content
            .modifier(TVStageScrollAnchor(
                hasFocus: heroContainsFocus == true,
                anchorID: Self.anchorID,
                isAtTop: $isAtTop
            ))
            .overlay(alignment: .bottom) {
                TVStageScrollArrow(isVisible: hasRails && isAtTop, isAtTop: isAtTop)
                    .environment(\.colorScheme, HomeStageMetrics.stageScheme) // Kinobühne: der Fuß ist in beiden Modi dunkel
            }
    }
}

private extension View {
    /// B-804: Ein vertikales Fokusband. Ohne Sektion sucht tvOS geometrisch, und der Wechsel
    /// hängt an der horizontalen Position (B-566, `TVCategoryCardGrid`). Immer über die Bandliste
    /// steuern — eine unbedingte Variante gäbe es, die Liste zu umgehen.
    @ViewBuilder
    func homeFocusBand(if isBand: Bool) -> some View {
        if isBand {
            focusSection()
        } else {
            self
        }
    }
}
