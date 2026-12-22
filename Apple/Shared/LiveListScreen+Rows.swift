import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-898 R7b — Die Zeilen der Live-Kategorienliste, abgetrennt von `LiveListScreen.swift` (Muster
// `CatalogGridScreen+Rows`).
//
// **Warum eine eigene Datei:** Die Hauptdatei beantwortet „welche Live-Kategorien zeigt dieser Tab und wann“, hier
// steht, wie die Liste aussieht: Titelzeile, Chips, Favoriten-Zeile, Kategoriezeilen und Jugendschutz-Zeile.
// Die Member sind modul-intern statt `private` (SE-0169 bindet `private` an die Datei).
extension LiveListContent {
    #if !os(tvOS)
    /// Titelzeile, Sprach-Chips, Favoriten-Zeile, Kategorien und Jugendschutz-Zeile sind **Zeilen derselben Liste**
    /// (B-898 R7b, Muster `CatalogGroupContent.listRows`): nichts steht fest über dem Inhalt.
    @ViewBuilder
    var listRows: some View {
        LeinwandPageTitle(Text(AppTab.liveTV.title), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth))
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        // B-441: Sprach-Pillen nur, wenn der Bestand mehr als eine Sprache anbietet.
        if availableLanguages.count > 1 {
            GenreChipRow(
                selection: languageSelection,
                genres: [allLanguagesLabel] + availableLanguages,
                horizontalPadding: categoryHorizontalInset,
                verticalPadding: Spacing.s8
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        // B-428: globaler Favoriten-Einstieg ganz oben — nur wenn AUFLÖSBARE Favoriten
        // dieser Art existieren (weder Waisen gelöschter
        // Quellen noch nach Provider-Refresh verschwundene Streams zählen mit).
        if favoriteCount > 0 {
            Button(action: { showsFavorites = true }, label: { favoritesRowLabel })
                .groupRowButtonStyle()
                .leinwandCategoryRow(horizontalInset: categoryHorizontalInset, colorScheme: colorScheme)
        }
        ForEach(sections) { section in
            if let title = section.title {
                Section(title) {
                    rows(for: section)
                }
            } else {
                rows(for: section)
            }
        }
        if let listFooter {
            ParentalListFooterRow(footer: listFooter, horizontalInset: categoryHorizontalInset)
        }
    }
    #endif

    /// Lade- und Leerzustand zeigen denselben Titel an derselben Stelle (Plan 4, Zustände).
    @ViewBuilder
    func titledState<State: View>(@ViewBuilder _ state: () -> State) -> some View {
        #if os(tvOS)
        state()
        #else
        CategoryTitledState(title: AppTab.liveTV.title, windowWidth: effectiveWindowWidth) { state() }
        #endif
    }

    var favoritesRowLabel: some View {
        CatalogCategoryRow(
            title: String(localized: "Favoriten"),
            count: favoriteCount,
            systemImage: "star.fill",
            showsChevron: true
        )
        .accessibilityLabel(Text("Favoriten, \(String(CountedText.entries(favoriteCount)))"))
    }

    @ViewBuilder
    func rows(for section: LiveGroupSection) -> some View {
        ForEach(section.rows) { row in
            // Button-Zeile + Wert-Navigation (B-426): an NavigationLink-Zeilen feuert
            // `.contextMenu` nicht (empirisch, iOS-26-Sim) — Muster `CatalogGridScreen`.
            Button {
                groupTarget = row
            } label: {
                groupRowLabel(row)
                    .contentShape(Rectangle())
            }
            .groupRowButtonStyle()
            .leinwandCategoryRow(horizontalInset: categoryHorizontalInset, colorScheme: colorScheme)
            .contextMenu {
                favoriteGroupButton(for: row)
                ParentalGroupLockMenuItem(subject: row.lockSubject)
                Button("Kategorie ausblenden", systemImage: "eye.slash") { hideGroup(row) }
            }
            #if os(iOS)
            // Zweite Oberfläche (Muster `ChannelGroupScreen`-Favoriten: Kontextmenü + Swipe):
            // der Listen-Langdruck ist mit synthetischen Events nicht verifizierbar — der
            // Swipe ist es, und am Gerät stehen damit beide Wege offen.
            .swipeActions(edge: .trailing) {
                Button("Ausblenden", systemImage: "eye.slash") {
                    hideGroup(row)
                }
            }
            // Ohne Tönung: Amber gehört nicht auf Symbole (Leitprinzip 3, Annahme A1).
            .swipeActions(edge: .leading) {
                favoriteGroupButton(for: row)
            }
            #endif
        }
    }

    func groupRowLabel(_ row: LiveGroupRow) -> some View {
        CatalogCategoryRow(
            title: row.groupTitle ?? untitledGroupKey,
            count: row.channelCount,
            systemImage: nil,
            showsChevron: true,
            isFavoriteGroup: row.isFavorite,
            isLocked: row.isLocked
        )
    }
}
