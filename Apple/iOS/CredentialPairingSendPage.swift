import SwiftUI
import IPTVDesignSystem

/// **Seitenrahmen der beiden Sendeseiten** der Kopplung (B-898 R10 E8b, V4): `CredentialPairingSendDraftView`
/// (Quellen) und `CredentialPairingSendKeyView` (MDBList-Schlüssel) bauten ihn bisher je einmal. Er besteht aus der
/// Bildlaufseite mit Seitentitel im Inhalt und dem Rand nach der **gemessenen Fensterbreite** (nie nach der Size
/// Class, Muster `SettingsPages`, `app-resizability`).
///
/// **Lesemaß:** Der Inhalt ist höchstens `GridMetrics.readableTextWidth` (640 pt) breit und sitzt links an der
/// Randlinie, auf der auch der Titel beginnt. Auf dem iPad (820 pt und mehr) laufen Formular, Knöpfe und Karten also
/// nicht über die ganze Seite; auf dem iPhone füllt der Inhalt die Breite zwischen den Rändern.
struct CredentialPairingSendPage<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Gemessene Fensterbreite für Rand und Titel; erst nach dem ersten Bild bekannt.
    @State private var windowWidth: CGFloat = 0

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    /// Höchstbreite des Inhalts: das Lesemaß des Rasters (640 pt, auf jeder Fensterbreite gleich).
    static var contentMaxWidth: CGFloat { GridMetrics(windowWidth: 0).readableTextWidth }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s24) {
                // Titel im Inhalt (B-898 R10a-10): Rand und Titel rechnen nach der gemessenen Fensterbreite.
                LeinwandPageTitle(
                    Text("An Apple TV senden"), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                    appliesHorizontalMargin: false
                )
                .designMeasured("sendPage.title")
                content
                    .frame(maxWidth: Self.contentMaxWidth, alignment: .leading)
                    .designMeasured("sendPage.content")
            }
            .padding(.horizontal, GridMetrics(windowWidth: effectiveWindowWidth).margin)
            .padding(.bottom, Spacing.s32)
        }
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar("An Apple TV senden", showsTitle: true)
    }
}

/// **Ergebniskarte der Sendeseiten** („Übertragen.“, „Übertragung abgebrochen.“, „Übertragung fehlgeschlagen“): Symbol,
/// Titel und Zeile in einer Karte auf `elevatedBackground`. Die Farbe des Symbols nennt der Aufrufer (Status in Text
/// primär, Fehler in Statusrot); der Zustand steht zusätzlich im Symbol und im Wort.
struct CredentialPairingSendOutcomeCard: View {
    let title: Text
    let detail: Text
    let image: String
    let tint: Color

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: Spacing.s16) {
            Image(systemName: image)
                .font(TextRole.pageTitle.font)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            title.font(TextRole.rowTitle.font)
            detail
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
        }
        .padding(Spacing.s32)
        .frame(maxWidth: .infinity)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
        )
        // Das Symbol ist Zierde (der Zustand steht im Titel); Titel und Zeile werden als eine Meldung vorgelesen.
        .accessibilityElement(children: .combine)
    }
}
