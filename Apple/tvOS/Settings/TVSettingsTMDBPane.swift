import SwiftUI
import IPTVDesignSystem
import IPTVKeyVending
import IPTVMetadata

/// „Metadaten“-Pane des tvOS-Split-Views (B-902 PR 7; zuvor Schalter-Pane „Mit TheTVDB anreichern“,
/// B-824, und davor ein reines Lesepane, B-822 PR 5b). Die Datei hieß bis B-902 PR 8
/// `TVSettingsTheTVDBPane.swift`.
///
/// **Ohne Schalter** (ADR 0013: TMDB ist ab Werk an): TMDB-Logo, der vorgeschriebene Quellenhinweis und
/// die Quelle mit Adresse und QR-Code (`TMDBAddressLine` — die Apple TV hat keinen Browser, F9
/// „Adresse und QR-Code bleiben“). Nur im Störfall folgt einer der drei Hinweise des Abholwegs. Der
/// TMDB-Teil hat bewusst nichts Fokussierbares: Es ist Lesestoff.
///
/// **Oben die Karte „MDBList“ (B-909 PR 4, `TVSettingsMDBListCard`)** — der einzige fokussierbare Teil des
/// Panes und das Ziel von „rechts“ aus der Rail; darunter der Lesestoff zu TMDB.
struct TVSettingsTMDBPane: View {
    /// B-909 PR 4: Die Karte „MDBList“ sitzt in diesem Bereich und öffnet ihren QR-Bildschirm über die Shell.
    let navigate: (TVSettingsRoute) -> Void

    private static let logoHeight: CGFloat = 40 // raster-ausnahme: Logohöhe, kein Abstand

    @Environment(\.colorScheme) private var colorScheme
    /// Ein neuer Schlüssel ändert die Auskunft — der Hinweis folgt ihm.
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) private var tokenGeneration = 0
    /// Ein später gescheiterter Abruf ändert **kein** Token, wohl aber die Auskunft: Der Vendor zählt
    /// dafür beim Wechsel seines Haltegrunds hoch, damit auch eine schon offene Seite neu liest.
    @AppStorage(TMDBKeyConfiguration.noticeGenerationKey) private var noticeGeneration = 0
    @State private var notice: MetadataKeyVendingNotice?

    private var presentation: TMDBSettingsPresentation {
        TMDBSettingsPresentation(notice: notice)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                caption("Metadaten")
                // Der fokussierbare Teil steht **oben**: Eine Karte unterhalb des sichtbaren Bereichs erreicht der
                // Fokus aus der Rail nicht (Sichtprüfung B-909 PR 4), und der TMDB-Teil darunter ist Lesestoff.
                TVSettingsMDBListCard(startTransfer: { navigate(.mdblistTransfer) })
                ForEach(presentation.rows(for: .tv), id: \.self) { row in
                    switch row {
                    case .attribution:
                        attributionCard
                    case .addressAndQR, .webLink:
                        sourceCard
                    case .notice(let notice):
                        KeyVendingNoticeRow(notice: notice)
                            .font(TextRole.meta.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                            .padding(.horizontal, Spacing.s40)
                    }
                }
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: [tokenGeneration, noticeGeneration]) {
            notice = await TMDBKeyVendingBootstrap.currentNotice()
        }
    }

    /// Section-Caption (Handoff: 27/700, letter-spacing 2, Uppercase) — identischer Stil zur
    /// „QUELLEN"-Caption im Quellen-Pane. Eine Funktion für „Metadaten“ (B-909 PR 4).
    private func caption(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    /// Logo und Pflichtsatz — als eine Karte, damit VoiceOver beides zusammen liest.
    private var attributionCard: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            TMDBLogoView(baseHeight: Self.logoHeight)
            Text(LegalNoticesText.tmdbAttribution)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
    }

    private var sourceCard: some View {
        TMDBAddressLine()
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.surface)
            )
    }
}
