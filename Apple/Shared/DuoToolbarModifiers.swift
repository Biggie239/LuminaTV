import SwiftUI

extension View {
    /// B-1003: Verhindert, dass iOS 27 (insbesondere auf dem iPhone Duo) die obere Navigationsleiste
    /// beim Scrollen einklappt. In Formularen mit geöffneter Tastatur ließ das Herunterscrollen
    /// „Sichern“ verschwinden; nach dem Schließen der Tastatur passte das Formular auf eine Seite,
    /// sodass kein Hochscrollen mehr möglich war und der Knopf dauerhaft verborgen blieb. Auf
    /// iOS 26 und tvOS ein No-op, damit der Deployment-Target 26 weiter baut.
    @ViewBuilder
    func navigationBarNeverMinimizes() -> some View {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            self.toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// B-815: Toolbar-Sichtbarkeit auf schmalen vertikalen Bars (Duo). API ab iOS 27;
/// darunter no-op, damit der Deployment-Target 26 weiter baut.
enum DuoToolbarVisibilityPriority {
    case low
    case high
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func duoVisibilityPriority(_ priority: DuoToolbarVisibilityPriority) -> some ToolbarContent {
        if #available(iOS 27.0, *) {
            switch priority {
            case .low:
                self.visibilityPriority(.low)
            case .high:
                self.visibilityPriority(.high)
            }
        } else {
            self
        }
    }
}
#endif
