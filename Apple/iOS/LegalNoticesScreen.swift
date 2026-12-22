import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// B-789: „Rechtliches" auf iPhone/iPad — Push aus „Über LuminaTV". Sechs Blöcke in der vom
/// Nutzer freigegebenen Reihenfolge: Open Source (B-911), Danksagungen/Lizenzen, TMDB-Hinweis, Nutzungsbedingungen,
/// Datenschutz, Impressum. TMDB-Hinweis und -Danksagung stehen **immer** (B-902 PR 7, ohne Schalter).
///
/// Form-Aufbau und Chrome folgen `ResetConfirmationScreen` (dieselbe Klasse Bildschirm: eine
/// gepushte Textseite unterhalb der Einstellungen), damit die Seite nicht als Fremdkörper wirkt.
/// Der Wortlaut selbst liegt in `LegalNoticesText`.
struct LegalNoticesScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL

    /// B-905 PR 6d: Ob dieser Build eigene EPG-Quellen anbietet; nur dann steht die Datenschutz-Ergänzung
    /// (`LegalNoticesText.privacyEPGSourcesAddendum`) hinter der Kurzfassung.
    let epgSourcesOffered: Bool

    init(epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild) {
        self.epgSourcesOffered = epgSourcesOffered
    }

    /// B-412-Muster: Das Ziel hängt am `Form`, nicht in einer der lazy Sektionen.
    @State private var isShowingVLCKitLicenseText = false
    @State private var isShowingLuminaTVLicenseText = false

    /// B-898 R10a-2: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    var body: some View {
        Form {
            // Titel als erste Zeile des Formulars (Bauart B), wie `SettingsPageScaffold`.
            LeinwandPageTitle(
                Text(LegalNoticesText.screenTitle),
                metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            openSourceSection
            acknowledgementsSection
            tmdbSection
            termsSection
            privacySection
            imprintSection
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        .leinwandFormBackground(colorScheme)
        .settingsContentWidth()
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(LegalNoticesText.screenTitle, showsTitle: true)
        .navigationDestination(isPresented: $isShowingVLCKitLicenseText) {
            LicenseTextScreen(title: LegalNoticesText.licenseTextRowTitle, resource: .vlcKit)
        }
        .navigationDestination(isPresented: $isShowingLuminaTVLicenseText) {
            LicenseTextScreen(title: LegalNoticesText.luminaTVLicenseRowTitle, resource: .luminaTV)
        }
    }

    // MARK: - Blöcke

    /// B-911: LuminaTV selbst. Die Adresse steht ausgeschrieben unter dem Knopf, damit der Weg zum Quellcode
    /// auch ohne Tippen lesbar ist.
    private var openSourceSection: some View {
        Section {
            Text(LegalNoticesText.openSourceSummary)
            Button {
                guard let url = URL(string: LuminaTVWebLinks.sourceCode) else { return }
                openURL(url)
            } label: {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    disclosureRow(title: LegalNoticesText.sourceCodeRowTitle, glyph: "arrow.up.right")
                    Text(verbatim: LuminaTVWebLinks.sourceCodeDisplay)
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        // Die Zeile hat keinen eigenen Rand unten; ohne Abstand säße die Adresse auf der Trennlinie.
                        .padding(.bottom, Spacing.s12)
                }
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Öffnet die Seite im Browser."))
            Button {
                isShowingLuminaTVLicenseText = true
            } label: {
                disclosureRow(title: LegalNoticesText.luminaTVLicenseRowTitle, glyph: "chevron.right")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
        } header: {
            Text(LegalNoticesText.openSourceTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    private var acknowledgementsSection: some View {
        Section {
            Text(LegalNoticesText.acknowledgementsIntro)
            Text(LegalNoticesText.vlcKitCredit)
            Button {
                isShowingVLCKitLicenseText = true
            } label: {
                disclosureRow(title: LegalNoticesText.licenseTextRowTitle, glyph: "chevron.right")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            webLinkRow(title: LegalNoticesText.vlcKitSourceRowTitle, urlString: LuminaTVWebLinks.vlcKitSource)
            Text(LegalNoticesText.tmdbCredit)
            Text(LegalNoticesText.mdblistCredit)
            Text(LegalNoticesText.introdbCredit)
            Text(LegalNoticesText.ratingsTrademarkNotice)
            Text(LegalNoticesText.imdbTrademarkLine)
        } header: {
            Text(LegalNoticesText.acknowledgementsTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    private var tmdbSection: some View {
        Section {
            // Die API-Bedingungen von TMDB verlangen Logo UND Satz, nicht nur den Satz.
            TMDBLogoView(baseHeight: Spacing.s20)
            Text(LegalNoticesText.tmdbAttribution)
            webLinkRow(title: LegalNoticesText.tmdbRowTitle, urlString: LuminaTVWebLinks.tmdb)
        } header: {
            Text(LegalNoticesText.tmdbNoticeTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    private var termsSection: some View {
        Section {
            ForEach(Array(LegalNoticesText.termsParagraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
            }
        } header: {
            Text(LegalNoticesText.termsTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    private var privacySection: some View {
        Section {
            Text(LegalNoticesText.privacySummary)
            PrivacyEPGSourcesAddendumView(epgSourcesOffered: epgSourcesOffered) { Text($0) }
            webLinkRow(title: LegalNoticesText.privacyRowTitle, urlString: LuminaTVWebLinks.privacy)
        } header: {
            Text(LegalNoticesText.privacyTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    private var imprintSection: some View {
        Section {
            Text(LegalNoticesText.imprintSummary)
            webLinkRow(title: LegalNoticesText.imprintRowTitle, urlString: LuminaTVWebLinks.imprint)
            LabeledContent("E-Mail", value: LegalNoticesText.imprintEmail)
                .accessibilityElement(children: .combine)
        } header: {
            Text(LegalNoticesText.imprintTitle)
        }
        .leinwandListRowBackground(colorScheme)
    }

    // MARK: - Zeilenbausteine

    /// Externer Link — öffnet den Browser. Auf iPhone/iPad gibt es dafür keinen QR-Umweg
    /// (den braucht nur die Apple TV, die keinen System-Browser hat).
    private func webLinkRow(title: LocalizedStringKey, urlString: String) -> some View {
        Button {
            guard let url = URL(string: urlString) else { return }
            openURL(url)
        } label: {
            disclosureRow(title: title, glyph: "arrow.up.right")
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .accessibilityHint(Text("Öffnet die Seite im Browser."))
    }

    private func disclosureRow(title: LocalizedStringKey, glyph: String) -> some View {
        SettingsActionRowLabel(title: title, trailingSymbol: glyph)
    }
}
