import SwiftUI
import IPTVDesignSystem
import IPTVModels

extension View {
    /// tvOS behält den System-Fokus-Schein; iOS verwendet die ruhige, flache Zeile.
    @ViewBuilder
    func sourceRowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.iptvTvFocus)
        #else
        buttonStyle(.plain)
        #endif
    }
}

extension SourceKind {
    var displayLabel: String {
        switch self {
        case .m3uURL: String(localized: "M3U-Playlist")
        case .xtream: String(localized: "Xtream")
        case .stalker: String(localized: "Stalker")
        }
    }
}
