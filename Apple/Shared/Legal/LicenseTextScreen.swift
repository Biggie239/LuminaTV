import SwiftUI
import IPTVDesignSystem

/// B-789: Der vollständige, mitgelieferte Lizenztext (GNU LGPL v2.1). Der Text wird
/// unverändert wiedergegeben, samt seiner eigenen Umbrüche — er ist rechtlich verbindlich und
/// nicht lokalisiert: Die LGPL gilt in ihrer englischen Originalfassung.
///
/// **iPhone/iPad und Apple TV zeigen ihn unterschiedlich, und das ist kein Stilentscheid.**
/// Auf iOS scrollt ein Finger durch nicht fokussierbare Blöcke. Auf tvOS gibt es keinen Finger:
/// Dort bewegt sich ein Scrollbereich nur, wenn der Fokus wandert. Die erste Fassung hatte auf
/// der Apple TV kein einziges fokussierbares Element — Gerätebefund vom 2026-09-04: Der Text
/// stand fest, nur der erste Bildschirm war lesbar, und weil der Fokus die gepushte Seite nie
/// betrat, verließ die Zurück-Taste die ganze App. Deshalb liegt der Text dort in
/// fokussierbaren Blöcken von etwa einer Bildschirmhöhe (`BundledLicenseText.chunked`).
///
/// `resource` wählt die beiliegende LGPL-Kopie (derzeit VLCKit auf beiden Plattformen).
struct LicenseTextScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: LocalizedStringKey
    let resource: BundledLicenseResource

    /// Einmal beim Aufbau gelesen, nicht bei jedem Neuzeichnen: 26 KB von der Platte gehören
    /// nicht in `body`.
    private let licenseText: String?

    init(title: LocalizedStringKey, resource: BundledLicenseResource) {
        self.title = title
        self.resource = resource
        self.licenseText = BundledLicenseText.load(resource)
    }

    #if os(tvOS)
    private var horizontalInset: CGFloat { Spacing.s80 }
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// B-898 R10a-2: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    /// Lesebreite des Lizenztexts auf breiten Fenstern (iPad): ab der Randlinie, nicht mittig (Annahme A4). Der Text
    /// bricht in 80 Spalten um; 640 pt reichen dafür in Standardschrift und entsprechen der Beschreibung auf den
    /// Detailseiten.
    private static let readingWidth: CGFloat = 640 // raster-ausnahme: Lesebreite wie die Beschreibung (DetailHead), A4

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    private var horizontalInset: CGFloat { GridMetrics(windowWidth: effectiveWindowWidth).margin }
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                // Eigene Überschrift statt `navigationTitle`: Auf der Apple TV zeichnete der
                // Navigationstitel eine große, halbtransparente Schrift MITTEN über den
                // Lizenztext (Screenshot-Befund 2026-09-04). Dieselbe Lösung wie in den übrigen
                // tvOS-Screens, die ihren Titel ebenfalls selbst setzen.
                Text(title)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Spacing.s32)
                #else
                // Titel als erste Zeile des Inhalts (Bauart B); die Randlinie trägt das Polster der Spalte.
                LeinwandPageTitle(
                    Text(title),
                    metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                    appliesHorizontalMargin: false
                )
                #endif
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.bottom, Spacing.s24)
            #if os(tvOS)
            .padding(.top, Spacing.s24)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DesignTokens.background(for: colorScheme))
        #if !os(tvOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(title, showsTitle: true)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if let licenseText {
            #if os(tvOS)
            focusableChunks(of: licenseText)
            #else
            scrollableChunks(of: licenseText)
            #endif
        } else {
            Text(LegalNoticesText.licenseTextLoadFailure)
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    #if !os(tvOS)
    /// B-846: In Blöcken statt als ein einziges `Text`: Bei den größten Textgrößen zeichnete die
    /// eine, viele Bildschirme hohe Textfläche nichts mehr, die Seite blieb leer.
    private func scrollableChunks(of text: String) -> some View {
        let chunks = BundledLicenseText.chunked(text)
        return LazyVStack(alignment: .leading, spacing: Spacing.s16) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
                Text(chunk)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    // Ohne diese beiden Zeilen kürzt SwiftUI den Text auf eine Zeile mit
                    // Auslassungspunkten, sobald er in keinen Vorschlag passt.
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: Self.readingWidth, alignment: .leading)
    }
    #endif

    #if os(tvOS)
    /// Blockweise fokussierbar — nur so lässt sich der Text mit der Fernbedienung überhaupt
    /// bewegen, und nur so betritt der Fokus die Seite, woran die Zurück-Taste hängt.
    private func focusableChunks(of text: String) -> some View {
        let chunks = BundledLicenseText.chunked(text)
        return VStack(alignment: .leading, spacing: Spacing.s8) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { index, chunk in
                TVReadingBlock(
                    colorScheme: colorScheme,
                    // Ansage nur beim ERSTEN Block: VoiceOver soll den Bedienhinweis einmal
                    // nennen, nicht drei Dutzend Mal vor jedem Abschnitt.
                    hint: index == 0 ? LegalNoticesText.licenseScrollHint : nil
                ) {
                    Text(chunk)
                        .font(TextRole.meta.font.monospaced())
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // Eigene Fokus-Sektion wie in den Einstellungs-Panes: Die Richtungstaste soll innerhalb
        // des Textes wandern und nicht quer herausspringen.
        .focusSection()
    }
    #endif
}
