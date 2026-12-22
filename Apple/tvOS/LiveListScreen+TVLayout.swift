import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// tvOS-Gesamtaufbau der LiveTV-Kategorien-Übersicht (B-533 ②, Task 2, Handoff-Design 8c) — löst
/// NUR auf tvOS die bisherige 1-Spalten-Endlosliste (`CatalogCategoryList`) ab; `LiveListContent`
/// verzweigt `list`/`liveHeader` per `#if os(tvOS)` hierher. iOS/iPadOS bleiben bei ihrem
/// bestehenden Aufbau byte-identisch (Produktentscheid-Dokument, Punkt „reine View-Ebene": Lade-/
/// Pagination-/Filter-Logik wird wiederverwendet, keine Schema-/Repository-Änderung).
///
/// Baut 1:1 auf dem Task-1-Muster (`CatalogGridScreen+TVLayout.swift`) auf — gleiche Kopfzeile,
/// gleiches `TVCategoryCardGrid`, gleiche Sektions-/Ausblenden-Logik. Zwei Unterschiede ggü.
/// Task 1 (beide Produktentscheid #11, `2026-07-18-redesign-produktentscheide.md`):
/// - Der Favoriten-Einstieg ist HIER kein erster Grid-Eintrag, sondern ein eigener „★ Favoriten"-
///   Chip in der Kopfzeile (NAVIGATION zu `FavoritesScreen`, kein Sprachfilter) — `TVCategoryCardGrid`
///   bekommt deshalb immer `favoritesEntry: nil`.
/// - Kein `title`-Parameter: LiveTV hat nur einen festen Titel (`AppTab.liveTV.title`), anders als
///   die generische `CatalogGroupContent` (Filme/Serien teilen sich eine View mit `kind`).
///
/// Routing/Ausblenden/Favoriten laufen über die BESTEHENDEN Bindings aus `LiveListScreen.swift`
/// (`groupTarget`, `hideGroup(_:)`, `showsFavorites`) — diese Datei fügt nur die Karten-Zuordnung
/// (`TVCategoryCardModel`, per `LiveGroupRow.id` zurückauflösbar) und den tvOS-Aufbau hinzu.
/// B-441/B-519-Sprachfilter-Logik (`CategoryLanguageTagger`/`availableLanguages`/
/// `languageSelection`) bleibt unverändert — nur `GenreChipRow`s Darstellung wird über die
/// bereits vorhandenen (Task 1) tvOS-Maße (Chip-Höhe 52, Font 26) gebracht.
///
/// Produktentscheide: #2 Jugendschutz-Sperre entfällt, #3 „Anpinnen" entfällt — beides bleibt
/// unverändert wie bisher (nur Ausblenden, kein Fußnotentext dazu).
extension LiveListContent {
    // MARK: - Kopfzeile (Titel + Gesamtzähler + Chips)

    /// Titel (Rolle Seitentitel, 57) + Gesamtzähler (Meta, 25) („<Summe der `filteredGroups.channelCount`> Sender") links;
    /// rechts die Sprach-Chips (tvOS-Maße) PLUS der „★ Favoriten"-Chip als LETZTER Chip, plus das
    /// bestehende „Ausgeblendete Kategorien verwalten"-Symbol (Muster Task 1: ohne dieses Symbol
    /// gäbe es in diesem Tab keinen tvOS-Weg mehr, versehentlich ausgeblendete Kategorien
    /// zurückzuholen). Der Zähler summiert `filteredGroups` (NICHT das ungefilterte `groups`) —
    /// er reagiert damit live auf einen Sprach-Chip-Wechsel, exakt wie Task 1.
    var tvLiveHeader: some View {
        HStack(alignment: .center, spacing: Spacing.s24) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(AppTab.liveTV.title)
                    // B-898 R7e: Rolle Seitentitel (57), Schrumpfen bis 80 % statt Kürzung.
                    .font(TextRole.pageTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .accessibilityAddTraits(.isHeader)
                Text(CountedText.stations(tvTotalCount))
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Spacer(minLength: Spacing.s24)
            // B-441: Sprach-Pillen nur, wenn der Bestand mehr als eine Sprache anbietet — dieselbe
            // Bedingung wie im iOS-Zweig (`list`), keine neue Filter-Logik.
            if availableLanguages.count > 1 {
                GenreChipRow(
                    selection: languageSelection,
                    genres: [allLanguagesLabel] + availableLanguages,
                    horizontalPadding: 0,
                    verticalPadding: 0
                )
            }
            tvFavoritesChip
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

    /// „★ Favoriten"-Chip (Handoff 8c) — KEIN Sprachfilter, sondern Navigation: öffnet den
    /// bestehenden `FavoritesScreen` über dasselbe `showsFavorites`-Binding, das die
    /// Favoriten-Zeile im iOS-Zweig (`listContent`) auch schon setzt. Nur sichtbar bei
    /// `favoriteCount > 0` (Produktentscheid #11) — sonst zeigt der Chip auf eine leere Liste.
    /// Trägt neben dem Stern-Symbol IMMER den Text „Favoriten" (Zustand nie nur über
    /// Farbe/Symbol) und bleibt bewusst ein eigenständiges Element NEBEN `GenreChipRow` statt
    /// einer Erweiterung von deren Auswahl-Logik (Task-Vorgabe: `GenreChipRow` bildet nur
    /// Sprachfilter ab, keine Navigation).
    @ViewBuilder
    private var tvFavoritesChip: some View {
        if favoriteCount > 0 {
            Button {
                showsFavorites = true
            } label: {
                Label {
                    Text("Favoriten")
                } icon: {
                    Image(systemName: "star.fill")
                }
                .font(TextRole.lineTitle.font(isTV: true))
                // Chip-Maße der TV-Skala (`GridMetrics.chip`: 56 hoch, Innenabstand 24).
                .frame(minHeight: GridMetrics(windowWidth: 1_920, isTV: true).chip.height)
                .padding(.horizontal, GridMetrics(windowWidth: 1_920, isTV: true).chip.inset)
            }
            .buttonStyle(.iptvTvFocus)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .background(Capsule().fill(DesignTokens.chipFill(for: colorScheme)))
            .accessibilityLabel(Text("Favoriten, \(String(CountedText.entries(favoriteCount)))"))
        }
    }

    // MARK: - Grid (je Sektion)

    /// `TVCategoryCardGrid` je Sektion (Sektionstitel als Zwischenüberschrift bei mehreren
    /// Quellen — Bestand-Muster `sections`), darunter EINE Bedien-Fußnote (Muster Task 1). Anders
    /// als Task 1 bekommt KEINE Sektion eine `favoritesEntry`-Karte — der Favoriten-Einstieg läuft
    /// hier ausschließlich über `tvFavoritesChip` in der Kopfzeile (Produktentscheid #11).
    @ViewBuilder
    var tvList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s40) {
                ForEach(sections) { section in
                    tvSection(section)
                }
                // B-876: neutrale Karte am Listenende, nur wenn es in dieser Liste Gesperrtes gibt.
                if let listFooter {
                    TVCategoryCardGrid(
                        rows: [], favoritesEntry: nil, onSelect: { _ in }, onHide: { _ in },
                        focusedCardID: $tvFocusedCategoryID, footer: listFooter, onFooterAction: tvPerformFooter
                    )
                }
                tvCategoryFootnote
            }
            .padding(.horizontal, categoryHorizontalInset)
            .padding(.top, Spacing.s32)
            .padding(.bottom, Spacing.s64)
        }
        .scrollPosition($tvFooterRestore.scroll)
        // B-866: Beim Abwärtsnavigieren aus den Pillen landet der Fokus auf der ersten Kategorie
        // (links oben), nicht auf der geometrisch nächsten Karte. Bewusst KEINE `focusSection`
        // am Raster (B-566-Performance, siehe `TVCategoryCardGrid`).
        .defaultFocus($tvFocusedCategoryID, tvFirstCategoryID, priority: .userInitiated)
    }

    private var tvFirstCategoryID: String? {
        sections.first?.rows.first?.id
    }

    @ViewBuilder
    private func tvSection(_ section: LiveGroupSection) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            if let sectionTitle = section.title {
                Text(sectionTitle)
                    .font(TextRole.rowTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            }
            TVCategoryCardGrid(
                rows: section.rows.map(tvCardModel(for:)),
                favoritesEntry: nil,
                onSelect: { tvSelectCard($0, in: section) },
                onHide: { tvHideCard($0, in: section) },
                onToggleFavorite: { tvToggleFavoriteCard($0, in: section) },
                focusedCardID: $tvFocusedCategoryID
            )
        }
    }

    /// `id` übernimmt `LiveGroupRow.id` (`"<sourceID>|<groupTitle>"`) unverändert — dieselbe ID
    /// löst `tvSelectCard`/`tvHideCard` unten zurück auf die konkrete Zeile auf.
    private func tvCardModel(for row: LiveGroupRow) -> TVCategoryCardModel {
        TVCategoryCardModel(
            id: row.id, title: row.groupTitle ?? untitledGroupKey, count: row.channelCount,
            isFavoriteGroup: row.isFavorite, isLocked: row.isLocked,
            lockSubject: row.lockSubject
        )
    }

    private func tvSelectCard(_ model: TVCategoryCardModel, in section: LiveGroupSection) {
        guard let row = section.rows.first(where: { $0.id == model.id }) else { return }
        groupTarget = row
    }

    private func tvHideCard(_ model: TVCategoryCardModel, in section: LiveGroupSection) {
        guard let row = section.rows.first(where: { $0.id == model.id }) else { return }
        hideGroup(row)
    }

    private func tvToggleFavoriteCard(_ model: TVCategoryCardModel, in section: LiveGroupSection) {
        guard let row = section.rows.first(where: { $0.id == model.id }) else { return }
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
        tvFooterRestore.restoresFocus = true
        footer.perform(model: parentalControl) { parentalSheetMode = $0 }
    }
}
