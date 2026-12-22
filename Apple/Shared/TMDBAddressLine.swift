import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

#if os(tvOS)
/// **Adresse und QR-Code zu TMDB** für das Metadaten-Pane der Apple TV (B-902 PR 7, F9 „Adresse und
/// QR-Code bleiben“). Die Apple TV hat keinen Browser; deshalb stehen die Adresse als Text und ein QR-Code
/// zu derselben Adresse neben dem Pflichtsatz und dem Logo (`TVSettingsTMDBPane`). Nicht fokussierbar — er
/// ist Lesestoff, keine Bedienfläche. Der Code kommt einmal erzeugt aus dem Paket (`TMDBAttribution.qrCode`).
///
/// **Nur dort:** Auf den Detailseiten steht seit dem Nutzerentscheid vom 2026-11-21 kein TMDB-Hinweis
/// mehr; die Attributionspflicht tragen „Rechtliches“ und die Einstellungen „Metadaten“.
struct TMDBAddressLine: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Kantenlänge des QR-Codes samt hellem Rand (ein QR-Code braucht eine ruhige Zone).
    private let codeSide: CGFloat = 96 // raster-ausnahme: QR-Kantenlänge samt Ruhezone, kein Abstand
    private let quietZone: CGFloat = Spacing.s8

    var body: some View {
        HStack(spacing: Spacing.s20) {
            if let code = TMDBAttribution.qrCode {
                Image(code, scale: 1, label: Text("QR-Code zu themoviedb.org"))
                    .interpolation(.none)
                    .resizable()
                    .frame(width: codeSide - 2 * quietZone, height: codeSide - 2 * quietZone)
                    .padding(quietZone)
                    .background(.white, in: RoundedRectangle(cornerRadius: Radius.tv.small))
            }
            Text(verbatim: TMDBAttribution.displayAddress)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
