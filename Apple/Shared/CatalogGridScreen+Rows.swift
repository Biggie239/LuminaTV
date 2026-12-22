import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-898 R7a — Die Zeilen der Kategorienliste, abgetrennt von `CatalogGridScreen.swift` (Muster `+Header`).
//
// **Warum eine eigene Datei:** Die Hauptdatei beantwortet „welche Kategorien zeigt dieser Tab und wann“,
// hier steht, wie die Liste aussieht: Titelzeile, Chips, Bühne, Favoriten-Zeile, Kategoriezeilen und
// Jugendschutz-Zeile. Die Member sind modul-intern statt `private` (SE-0169 bindet `private` an die Datei).
extension CatalogGroupContent {
    /// Titelzeile, Chips und Bühne sind Zeilen der Liste (B-898 R7a): nichts steht fest über dem Inhalt.
    #if !os(tvOS)
    var titleRow: some View {
        LeinwandPageTitle(Text(title), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth))
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// B-506: Eine einzelne Serien-Pille erklärt nur den Kontext und filtert nicht.
    @ViewBuilder
    var chipRow: some View {
        if let presentation = filterPresentation, presentation.isVisible {
            GenreChipRow(
                selection: languageSelection,
                genres: presentation.options,
                horizontalPadding: categoryHorizontalInset,
                verticalPadding: Spacing.s8
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// Lade- und Leerzustand zeigen denselben Titel an derselben Stelle (Plan 4, Zustände).
    @ViewBuilder
    func titledState<State: View>(showsTitle: Bool, @ViewBuilder _ state: () -> State) -> some View {
        if showsTitle {
            CategoryTitledState(title: title, windowWidth: effectiveWindowWidth) { state() }
        } else {
            state()
        }
    }
    #else
    func titledState<State: View>(showsTitle: Bool, @ViewBuilder _ state: () -> State) -> some View { state() }
    #endif

    @ViewBuilder
    var listRows: some View {
        // **Nur iOS/iPadOS:** Auf der Apple TV hängt der Kopf im Scroll-Stapel
        // (`CatalogGridScreen+TVLayout`), nicht in einer Liste — und `listRowSeparator` gibt es
        // dort gar nicht. Ohne diese Klammer bricht der tvOS-Bau, obwohl der Weg nie läuft.
        #if !os(tvOS)
        titleRow
        chipRow
        if let heroHeader = heroHeader() {
            heroHeader
                // Volle Breite ohne Listen-Einzug und ohne Trennlinie: Der Kopf ist eine Fläche,
                // keine Zeile. Ohne das säße er im Zeilenraster und bekäme oben wie unten einen
                // Strich (Plan Abschnitt 9, Rückfall aus Risiko 3).
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                // **Randlos seit B-800:** Die äußeren Karten der Coverflow-Bühne reichen bewusst
                // über den Bildschirmrand hinaus — ein seitlicher Einzug schnitte sie doppelt ab,
                // einmal am Einzug und einmal an der Kante. Der Vorgänger-Kopf war eine Fläche
                // mit Rand und brauchte ihn deshalb.
                .padding(.bottom, Spacing.s12)
        }
        #endif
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
        #if !os(tvOS)
        if let listFooter {
            ParentalListFooterRow(footer: listFooter, horizontalInset: categoryHorizontalInset)
        }
        #endif
    }

    @ViewBuilder
    func rows(for section: CatalogGroupSection) -> some View {
        ForEach(section.rows) { row in
            // Button-Zeile + Wert-Navigation statt NavigationLink (B-426): an
            // NavigationLink-Zeilen feuert `.contextMenu` nicht (empirisch, iOS-26-Sim,
            // am Link wie am Label getestet) — Button + `.contextMenu` ist das bewährte
            // Zeilen-Muster (`ChannelGroupScreen`/`SourceRow`).
            Button {
                groupTarget = row
            } label: {
                groupRowLabel(row)
                    .contentShape(Rectangle())
            }
            .groupRowButtonStyle()
            .leinwandCategoryRow(
                horizontalInset: categoryHorizontalInset,
                colorScheme: colorScheme
            )
            .contextMenu {
                favoriteGroupButton(for: row)
                ParentalGroupLockMenuItem(subject: row.lockSubject(kind: kind))
                hideGroupButton(for: row)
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

    func groupRowLabel(_ row: CatalogGroupRow) -> some View {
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
