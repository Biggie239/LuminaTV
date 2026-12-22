import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

private let tvCatalogHeroTopSpacing: CGFloat = Spacing.s32

/// tvOS-Gesamtaufbau der Kategorien-Übersichten Filme/Serien (B-533 ②, Task 1, Handoff-Design
/// 7b/8e) — löst NUR auf tvOS die bisherige 1-Spalten-Endlosliste (`CatalogCategoryList`) ab;
/// `CatalogGridScreen.list`/`.catalogHeader` verzweigen per `#if os(tvOS)` hierher. iOS/iPadOS
/// bleiben bei ihrem bestehenden Aufbau byte-identisch (Produktentscheid-Dokument, Punkt „reine
/// View-Ebene": Lade-/Pagination-/Filter-Logik wird wiederverwendet, keine Schema-/Repository-
/// Änderung).
///
/// Routing/Ausblenden/Favoriten laufen über die BESTEHENDEN Bindings aus `CatalogGridScreen.swift`
/// (`groupTarget`, `hideGroup(_:)`, `showsFavorites`) — diese Datei fügt nur die Karten-Zuordnung
/// (`TVCategoryCardModel`, per `CatalogGroupRow.id` zurückauflösbar) und den tvOS-Aufbau hinzu.
/// B-441/B-519-Sprachfilter-Logik (`CategoryLanguageTagger`/`filterPresentation`/
/// `languageSelection`, `CatalogGridScreen+LanguageFilter.swift`) bleibt unverändert — nur
/// `GenreChipRow`s Darstellung wird über die bereits vorhandenen Größen-Parameter plus den neuen,
/// additiven `fontSize`-Parameter (`GenreChipRow.swift`, Default 12 bewahrt das iOS-Aussehen) auf
/// die tvOS-Maße (Chip-Höhe 52, Font 26) gebracht.
///
/// Produktentscheide: #2 Jugendschutz-
/// Sperre entfällt, #3 „Anpinnen" entfällt — beides bleibt unverändert wie bisher (nur Ausblenden).
extension CatalogGroupContent {
    // MARK: - Kopfzeile (Titel + Gesamtzähler + Chips)

    /// Titel (Rolle Seitentitel, 57) + Gesamtzähler (Meta, 25) („<Summe der `filteredGroups.channelCount`> Titel") links;
    /// Sprach-Chips (tvOS-Maße) + „Inhalt verwalten" rechts. Der Zähler
    /// summiert `filteredGroups` (NICHT das ungefilterte `groups`) — er soll dieselbe Menge
    /// zählen, die das Grid darunter tatsächlich zeigt, und reagiert damit live auf einen
    /// Sprach-Chip-Wechsel (Task-Brief, exakter Wert).
    ///
    /// Das Verwalten-Symbol ist kein Teil der Handoff-Kopfzeilen-Beschreibung dieser Zeile, bleibt
    /// hier aber erhalten: ohne einen tvOS-Einstiegspunkt gäbe es in diesem Tab keinen Weg mehr,
    /// versehentlich ausgeblendete Kategorien zurückzuholen (Bestandsfunktion, kleines reversibles
    /// Layout-Detail — Sichtabnahme kann die Platzierung noch verschieben).
    var tvCatalogHeader: some View {
        HStack(alignment: .center, spacing: Spacing.s24) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(title)
                    // B-898 R7e: Rolle Seitentitel (57), Schrumpfen bis 80 % statt Kürzung.
                    .font(TextRole.pageTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .accessibilityAddTraits(.isHeader)
                Text(CountedText.titles(tvTotalCount))
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Spacer(minLength: Spacing.s24)
            if let presentation = filterPresentation, presentation.isVisible {
                GenreChipRow(
                    selection: languageSelection,
                    genres: presentation.options,
                    horizontalPadding: 0,
                    verticalPadding: 0
                )
            }
            if sources.first != nil {
                Button(
                    "Inhalt verwalten",
                    systemImage: "line.3.horizontal.decrease",
                    action: openContentOverviewAction()
                )
                .labelStyle(.iconOnly)
                .font(TextRole.lineTitle.font(isTV: true))
                .frame(width: ControlMetrics.tv.glassCircle, height: ControlMetrics.tv.glassCircle)
                .iptvGlassCircle(interactive: true)
                .buttonStyle(.iptvGlass)
            }
        }
        .padding(.horizontal, categoryHorizontalInset)
        .padding(.top, Spacing.s40)
        .padding(.bottom, Spacing.s24)
        .background(DesignTokens.background(for: colorScheme))
    }

    private var tvTotalCount: Int {
        filteredGroups.reduce(0) { $0 + $1.channelCount }
    }

    // MARK: - Grid (je Sektion)

    /// `TVCategoryCardGrid` je Sektion (Sektionstitel als Zwischenüberschrift bei mehreren
    /// Quellen — Bestand-Muster `sections`), darunter EINE Bedien-Fußnote (Muster
    /// `TVSettingsSourcesPane.footnote`, B-525 Task 2: eine Fußnote am Ende der Scroll-Spalte,
    /// nicht je Karte/Sektion wiederholt). Favoriten-Karte NUR in der ERSTEN Sektion
    /// (Bestand-Muster `listRows`: der Favoriten-Einstieg steht heute ebenfalls einmal VOR allen
    /// Sektionen, nicht je Sektion wiederholt).
    ///
    /// Sind ALLE Kategorien ausgeblendet, liefert `sections` keine
    /// Zeile mehr — `body` (`CatalogGridScreen.swift`) betritt diesen Zweig trotzdem, sobald
    /// Favoriten existieren (`groups.isEmpty && favoriteCount == 0` greift dann nicht). Ohne den
    /// Sonderfall unten verlöre der Screen den EINZIGEN Favoriten-Zugang (die Fußnote allein
    /// ersetzt keine Navigation) — analog zum iOS-`listRows`-Pfad, dessen Favoriten-Zeile
    /// ebenfalls unabhängig von `sections` steht.
    @ViewBuilder
    var tvList: some View {
        VStack(alignment: .leading, spacing: 0) {
            // B-800: Bühne und Raster sind getrennte Fokusbereiche. Beim Wechsel nach unten
            // klappt die Bühne nach oben weg; aus der ersten Karte lässt sie sich wiederholen.
            if let heroHeader = heroHeader(onMoveDown: focusFirstCategory) {
                heroHeader
                    .focusSection()
                    .padding(.horizontal, categoryHorizontalInset)
                    .padding(.top, tvCatalogHeroTopSpacing)
                    .frame(
                        height: tvHeroTransition.isStageVisible
                            ? CoverflowStageMetrics.tv.height + tvCatalogHeroTopSpacing
                            : 0,
                        alignment: .top
                    )
                    .offset(
                        y: tvHeroTransition.isStageVisible
                            ? 0
                            : -(CoverflowStageMetrics.tv.height + tvCatalogHeroTopSpacing)
                    )
                    .clipped()
                    .opacity(tvHeroTransition.isStageVisible ? 1 : 0)
                    .allowsHitTesting(tvHeroTransition.isStageVisible)
                    .accessibilityHidden(!tvHeroTransition.isStageVisible)
            }
            if tvHeroTransition.isReturnGuideFocusable {
                tvHeroReturnGuide
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s40) {
                if sections.isEmpty, favoriteCount > 0 {
                    TVCategoryCardGrid(
                        rows: [],
                        favoritesEntry: tvFavoritesCardModel,
                        onSelect: { _ in showsFavorites = true },
                        onHide: { _ in },
                        focusedCardID: $tvFocusedCategoryID,
                        onCardFocusChanged: handleCategoryFocusChange,
                        onCardLongPress: { tvContextMenuOpen = true }
                    )
                } else {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        tvSection(
                            section,
                            showsFavorites: index == 0 && favoriteCount > 0
                        )
                    }
                }
                // B-876: neutrale Karte am Listenende, nur wenn es in dieser Liste Gesperrtes gibt.
                if let listFooter {
                    TVCategoryCardGrid(
                        rows: [], favoritesEntry: nil, onSelect: { _ in }, onHide: { _ in },
                        focusedCardID: $tvFocusedCategoryID, onCardFocusChanged: handleCategoryFocusChange,
                        footer: listFooter, onFooterAction: tvPerformFooter
                    )
                }
                tvCategoryFootnote
                }
                .padding(.horizontal, categoryHorizontalInset)
                .padding(.bottom, Spacing.s64)
            }
            // Dieser Abstand gehört zur festen Bildschirmstruktur, nicht zum scrollenden Inhalt:
            // Ein fokussierter Eintrag darf ihn nicht unter die Kategorie-Kopfzeile wegscrollen.
            .padding(.top, tvCatalogHeroTopSpacing)
            // Beim Einklappen gewinnt die Kategorien-Scrollfläche an Höhe. Der Anfang bleibt
            // dabei der stabile Anker, statt dass SwiftUI die Liste zum Ende verschiebt.
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .scrollPosition($tvCategoryScroll)
            // B-866: Beim Abwärtsnavigieren aus den Pillen oder der Bühne landet der Fokus auf der
            // ersten Kategorie (links oben), nicht auf der geometrisch nächsten Karte. Bewusst
            // KEINE `focusSection` am Raster (B-566-Performance, siehe `TVCategoryCardGrid`).
            .defaultFocus($tvFocusedCategoryID, tvFirstCategoryID, priority: .userInitiated)
        }
        // Befund A: Verlässt der Fokus die Karten nach außen (obere App-Leiste), klappt die Bühne
        // in genau diesem Zug auf. Karte, Anker und Bühne werden als EIN Wert beobachtet — nur so
        // ist „Karte → Anker" nie mit „Karte → Leiste" zu verwechseln. Kein Zeitfenster, kein Task.
        .onChange(of: tvFocusOwner) { oldOwner, newOwner in
            handleFocusOwnerChange(from: oldOwner, to: newOwner)
        }
        .onChange(of: tvHeroStageFocused) { _, isFocused in
            if isFocused {
                tvHeroTransition.stageBecameFocused()
            }
        }
    }

    @ViewBuilder
    private func tvSection(
        _ section: CatalogGroupSection,
        showsFavorites: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            if let sectionTitle = section.title {
                Text(sectionTitle)
                    .font(TextRole.rowTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            }
            TVCategoryCardGrid(
                rows: section.rows.map(tvCardModel(for:)),
                favoritesEntry: showsFavorites ? tvFavoritesCardModel : nil,
                onSelect: { tvSelectCard($0, in: section) },
                onHide: { tvHideCard($0, in: section) },
                onToggleFavorite: { tvToggleFavoriteCard($0, in: section) },
                focusedCardID: $tvFocusedCategoryID,
                onCardFocusChanged: handleCategoryFocusChange,
                onCardLongPress: { tvContextMenuOpen = true }
            )
        }
    }

    private var tvFirstCategoryID: String? {
        if favoriteCount > 0 { return tvFavoritesCardModel.id }
        return sections.first?.rows.first?.id
    }

    /// Native Fokusbrücke über die volle Rasterbreite. Sie bleibt montiert, während die Bühne
    /// wieder aufklappt, damit tvOS nicht zwischenzeitlich zur Kopfleiste ausweicht.
    private var tvHeroReturnGuide: some View {
        Color.clear
        .frame(maxWidth: .infinity)
        .frame(height: Spacing.hairlineTV)
        .contentShape(Rectangle())
        // Kein Button: tvOS darf hier weder Material noch Fokusring zeichnen. Der Anker ist nur
        // bei eingeklappter Bühne Teil des Fokuswegs und kann den Weg nach unten nie unterbrechen.
        .focusable(tvHeroTransition.isReturnGuideFocusable)
        .focusEffectDisabled()
        .focused($tvHeroReturnGuideFocused)
        .accessibilityHidden(true)
        .onChange(of: tvHeroReturnGuideFocused) { _, isFocused in
            if isFocused {
                restoreHeroFocus()
            }
        }
    }

    private func focusFirstCategory() {
        guard tvHeroTransition == .expanded, let firstCategoryID = tvFirstCategoryID else { return }
        tvHeroTransition.moveToContent()
        tvHeroStageFocused = false
        tvFocusedCategoryID = firstCategoryID
    }

    private func handleCategoryFocusChange(_ categoryID: String, isFocused: Bool) {
        guard isFocused else { return }
        tvFocusedCategoryID = categoryID
        // Jede offene Phase zählt: Der Fokus kann von der oberen Leiste oder den Sprachfiltern
        // direkt auf eine Karte springen, an der offenen Bühne vorbei, oder vom Anker, wenn die
        // Bühne den Fokus nach dem Aufklappen nicht übernommen hat.
        guard tvHeroTransition != .collapsed else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            tvHeroTransition.contentBecameFocused()
        }
    }

    private var tvFocusOwner: CoverflowStagePresentation.FocusOwner {
        .init(
            cardID: tvFocusedCategoryID,
            isReturnGuideFocused: tvHeroReturnGuideFocused,
            isStageFocused: tvHeroStageFocused
        )
    }

    /// Detailseite, Favoriten, die Seite „Inhalt" oder die PIN-Eingabe der letzten Karte sind
    /// offen: Der Fokus verlässt die Karten dann gewollt, nicht nach außen. Ohne die PIN-Eingabe hier
    /// klappte die Bühne beim Öffnen der Eingabe auf (B-876 PR 9, am Simulator gemessen) und die Liste
    /// sprang nach oben — „Wieder sperren" war danach nicht mehr erreichbar.
    private var isPresentingCategoryTarget: Bool {
        groupTarget != nil || showsFavorites || showsContentOverview || parentalSheetMode != nil
    }

    private func handleFocusOwnerChange(
        from oldOwner: CoverflowStagePresentation.FocusOwner,
        to newOwner: CoverflowStagePresentation.FocusOwner
    ) {
        // Das Kontextmenü „Kategorie ausblenden" nimmt der Karte den Fokus wie ein Weg nach
        // außen. Es meldet sich über den langen Druck vorher an (belegt: ~130 ms vor dem
        // Fokusverlust); der nächste Fokus im Inhalt — Rückkehr nach Abbruch oder Ausblenden — ist
        // das Ende des Menüs.
        if newOwner.isInsideContent { tvContextMenuOpen = false }
        withAnimation(.easeOut(duration: 0.18)) {
            let didReopen = tvHeroTransition.focusMoved(
                from: oldOwner, to: newOwner,
                isPresentingTarget: isPresentingCategoryTarget || tvContextMenuOpen
            )
            if didReopen { tvCategoryScroll.scrollTo(edge: .top) }
        }
    }

    private func restoreHeroFocus() {
        guard tvHeroTransition == .collapsed else { return }
        withAnimation(.easeOut(duration: 0.18), completionCriteria: .logicallyComplete) {
            tvHeroTransition.requestStage()
        } completion: {
            guard tvHeroTransition == .expanding else { return }
            tvHeroStageFocused = true
        }
    }

    /// `id` übernimmt `CatalogGroupRow.id` (`"<sourceID>|<groupTitle>"`) unverändert — dieselbe
    /// ID löst `tvSelectCard`/`tvHideCard` unten zurück auf die konkrete Zeile auf.
    private func tvCardModel(for row: CatalogGroupRow) -> TVCategoryCardModel {
        TVCategoryCardModel(
            id: row.id, title: row.groupTitle ?? untitledGroupKey, count: row.channelCount,
            isFavoriteGroup: row.isFavorite, isLocked: row.isLocked,
            lockSubject: row.lockSubject(kind: kind)
        )
    }

    private var tvFavoritesCardModel: TVCategoryCardModel {
        TVCategoryCardModel(
            id: "favorites", title: String(localized: "Favoriten"), count: favoriteCount, isFavorites: true
        )
    }

    private func tvSelectCard(_ model: TVCategoryCardModel, in section: CatalogGroupSection) {
        if model.isFavorites {
            showsFavorites = true
            return
        }
        guard let row = section.rows.first(where: { $0.id == model.id }) else { return }
        groupTarget = row
    }

    private func tvHideCard(_ model: TVCategoryCardModel, in section: CatalogGroupSection) {
        guard !model.isFavorites, let row = section.rows.first(where: { $0.id == model.id }) else { return }
        hideGroup(row)
    }

    private func tvToggleFavoriteCard(_ model: TVCategoryCardModel, in section: CatalogGroupSection) {
        guard !model.isFavorites, let row = section.rows.first(where: { $0.id == model.id }) else { return }
        setGroupFavorite(row, isFavorite: !row.isFavorite)
    }

    /// Ohne Jugendschutz-Satz (Produktentscheid #2); „anpinnen" (#3) ist seit B-834 der
    /// Favoriten-Stern — beide Wege hängen am langen Druck.
    private var tvCategoryFootnote: some View {
        // B-876 PR 8: Mit offener Sitzung kommt „Kategorie sperren" ins Menü — der Hinweis nennt es dann.
        Text(parentalControl.canOfferLocking
            ? LocalizedStringKey("Gedrückt halten: Favorit, Sperre oder Kategorie ausblenden")
            : LocalizedStringKey("Gedrückt halten: Favorit oder Kategorie ausblenden"))
            .font(TextRole.meta.font(isTV: true))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// B-876: Aktion der letzten Karte — „anzeigen" öffnet die PIN-Eingabe am Bildschirm, „Wieder sperren" sperrt.
    func tvPerformFooter(_ footer: ParentalListFooter) {
        tvRestoreFooterFocus = true
        footer.perform(model: parentalControl) { parentalSheetMode = $0 }
    }
}
