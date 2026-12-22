import SwiftUI
import IPTVSync

/// Sortier-Menü des Titel-Rasters — eigener Dateischnitt (Muster `+Grid`/`+CardActions`), seit
/// B-640 `CatalogGroupGridScreen.swift` die Längen-Schwelle riss.
extension CatalogGroupGridScreen {
    /// Toolbar-Sortier-Menü (B-439). `Menu` mit fokussierbaren `Button`-Zeilen — bewusst KEIN
    /// `Picker` (tvOS-27-Leerseiten-Klasse B-416); Häkchen markiert die aktive Wahl. Auf tvOS
    /// (Task 3) hängt `+TVLayout.swift` dasselbe Menü in `TVPosterGridChrome`s Sortier-Kreis.
    var sortMenu: some View {
        Menu {
            ForEach(CatalogSortOrder.allCases, id: \.self) { option in
                Button {
                    sortRaw = option.rawValue
                } label: {
                    if sort == option {
                        Label(Self.sortLabel(option), systemImage: "checkmark")
                    } else {
                        Text(Self.sortLabel(option))
                    }
                }
            }
        } label: {
            Label("Sortieren", systemImage: "arrow.up.arrow.down")
        }
        #if !os(tvOS)
        // DES-0011: Toolbar-Symbole monochrom; Amber nur für einen Zustand. Ein `Menu` in der
        // Toolbar übernimmt die App-Tönung und ignoriert `foregroundStyle` am Label — deshalb
        // die Tönung am Menü selbst.
        .tint(.primary)
        #endif
    }


    static func sortLabel(_ sort: CatalogSortOrder) -> LocalizedStringKey {
        switch sort {
        case .nameAsc: "A–Z"
        case .nameDesc: "Z–A"
        case .recentlyAdded: "Neueste zuerst"
        case .oldestAdded: "Älteste zuerst"
        }
    }
}
