import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// B-789: „Rechtliches" auf der Apple TV — Push aus dem Über-Pane über `TVSettingsRoute`
/// (B-412-Muster, Registrierung an der Shell). Zeigt dieselben Blöcke wie
/// `LegalNoticesScreen` auf dem iPhone (TMDB-Hinweis immer, B-902 PR 7); abweichend ist nur die Darstellung: Karten statt
/// Formularzeilen, Schriftrollen aus `TextRole` (nichts unter 25 pt), 80 pt overscan-sichere Ränder
/// (B-525, Maße und Rollen nach R10b-5b).
///
/// **Weblinks:** Die Apple TV hat keinen System-Browser. Die vollständige Datenschutzerklärung
/// und das Impressum gehen deshalb über denselben QR-Weg wie im Über-Pane; die beiden übrigen Adressen
/// (VLCKit-Quellcode, TMDB) stehen als Text — sie sind kurz, informativ und keine Aktion, für
/// die weitere Codes auf der Seite lohnten. Der Quellcode von LuminaTV bekommt dagegen einen eigenen Code
/// (B-911), weil die GPL den Weg dorthin verlangt.
struct TVLegalNoticesScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    let navigate: (TVSettingsRoute) -> Void
    /// B-905 PR 6d (N-8): Ob dieser Build eigene EPG-Quellen anbietet; nur dann steht die Datenschutz-
    /// Ergänzung (`LegalNoticesText.privacyEPGSourcesAddendum`) hinter der Kurzfassung — auch auf Apple TV.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    // raster-ausnahme: Pixelmaß des QR-Codes (Kantenlänge des Bilds, kein Abstand)
    private static let qrDimension: CGFloat = 200
    // raster-ausnahme: Lesebreite der Seite „Rechtliches“, unverändert gegenüber vorher
    private static let readingWidth: CGFloat = 1_100

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s40) {
                Text(LegalNoticesText.screenTitle)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)

                openSourceBlock
                acknowledgementsBlock
                tmdbBlock
                termsBlock
                privacyBlock
                imprintBlock
            }
            .frame(maxWidth: Self.readingWidth, alignment: .leading)
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .focusSection()
    }

    // MARK: - Blöcke

    /// B-911: wie der Datenschutz-Block: Text und ausgeschriebene Adresse links, QR-Code zum Repo rechts; darunter die
    /// Zeile zum GPL-Volltext.
    private var openSourceBlock: some View {
        block(title: LegalNoticesText.openSourceTitle) {
            card {
                HStack(alignment: .top, spacing: Spacing.s32) {
                    VStack(alignment: .leading, spacing: Spacing.s20) {
                        bodyText(LegalNoticesText.openSourceSummary)
                        Text(LegalNoticesText.sourceCodeRowTitle)
                            .font(TextRole.meta.font.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        footnoteText(LuminaTVWebLinks.sourceCodeDisplay)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    qrCard(urlString: LuminaTVWebLinks.sourceCode)
                }
            }
            licenseRow(title: LegalNoticesText.luminaTVLicenseRowTitle, route: .luminaTVLicenseText)
        }
    }

    private var acknowledgementsBlock: some View {
        block(title: LegalNoticesText.acknowledgementsTitle) {
            card {
                VStack(alignment: .leading, spacing: Spacing.s16) {
                    bodyText(LegalNoticesText.acknowledgementsIntro)
                    bodyText(LegalNoticesText.vlcKitCredit)
                    footnoteText(LuminaTVWebLinks.vlcKitSource)
                    // B-909 PR 4: dieselben Zeilen wie auf iPhone und iPad (Danksagung MDBList, Markenhinweis
                    // zu den Diensten, Pflichtzeile von IMDb).
                    bodyText(LegalNoticesText.mdblistCredit)
                    bodyText(LegalNoticesText.introdbCredit)
                    bodyText(LegalNoticesText.ratingsTrademarkNotice)
                    bodyText(LegalNoticesText.imdbTrademarkLine)
                }
            }
            licenseTextRow
        }
    }

    private var licenseTextRow: some View {
        licenseRow(title: LegalNoticesText.licenseTextRowTitle, route: .vlcKitLicenseText)
    }

    private func licenseRow(title: LocalizedStringKey, route: TVSettingsRoute) -> some View {
        Button {
            navigate(route)
        } label: {
            HStack {
                Text(title)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: Spacing.s16)
                Image(systemName: "chevron.right")
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.surface)
            )
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(title))
    }

    private var tmdbBlock: some View {
        block(title: LegalNoticesText.tmdbNoticeTitle) {
            card {
                VStack(alignment: .leading, spacing: Spacing.s20) {
                    // Die API-Bedingungen von TMDB verlangen Logo UND Satz, nicht nur den Satz. Dazu die
                    // Adresse als Text (die Apple TV hat keinen Browser).
                    TMDBLogoView(baseHeight: 36)
                    bodyText(LegalNoticesText.tmdbAttribution)
                    bodyText(LegalNoticesText.tmdbCredit)
                    footnoteText(LuminaTVWebLinks.tmdb)
                }
            }
        }
    }

    private var termsBlock: some View {
        block(title: LegalNoticesText.termsTitle) {
            card {
                VStack(alignment: .leading, spacing: Spacing.s20) {
                    ForEach(Array(LegalNoticesText.termsParagraphs.enumerated()), id: \.offset) { _, paragraph in
                        bodyText(paragraph)
                    }
                }
            }
        }
    }

    private var privacyBlock: some View {
        block(title: LegalNoticesText.privacyTitle) {
            card {
                HStack(alignment: .top, spacing: Spacing.s32) {
                    VStack(alignment: .leading, spacing: Spacing.s20) {
                        bodyText(LegalNoticesText.privacySummary)
                        PrivacyEPGSourcesAddendumView(epgSourcesOffered: epgSourcesOffered) { bodyText($0) }
                        Text(LegalNoticesText.privacyRowTitle)
                            .font(TextRole.meta.font.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    qrCard(urlString: LuminaTVWebLinks.privacy)
                }
            }
        }
    }

    /// Derselbe QR-Weg wie im Über-Pane (B-514/B-751): heller Ruhehintergrund direkt hinter dem
    /// Code, Adresse nur als VoiceOver-Wert — ausgeschrieben brach sie dort um.
    private func qrCard(urlString: String) -> some View {
        VStack(spacing: Spacing.s16) {
            if let image = QRCodeImage.make(from: urlString, dimension: Self.qrDimension) {
                image
                    .interpolation(.none)
                    .resizable()
                    .frame(width: Self.qrDimension, height: Self.qrDimension)
                    .padding(Spacing.s16)
                    .background(
                        DesignTokens.elevatedBackground(for: .light),
                        in: RoundedRectangle(cornerRadius: Radius.tv.medium, style: .continuous)
                    )
            } else {
                Text("QR-Code konnte nicht erzeugt werden.")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .frame(width: Self.qrDimension, height: Self.qrDimension)
            }

            Text("Mit dem iPhone scannen")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("QR-Code zum Öffnen auf dem iPhone"))
        .accessibilityValue(Text(urlString))
    }

    /// Wie der Datenschutz-Block: Kurztext links, QR-Code zum Web-Impressum rechts.
    private var imprintBlock: some View {
        block(title: LegalNoticesText.imprintTitle) {
            card {
                HStack(alignment: .top, spacing: Spacing.s32) {
                    VStack(alignment: .leading, spacing: Spacing.s20) {
                        bodyText(LegalNoticesText.imprintSummary)
                        Text(LegalNoticesText.imprintEmail)
                            .font(TextRole.body.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        Text(LegalNoticesText.imprintRowTitle)
                            .font(TextRole.meta.font.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    qrCard(urlString: LuminaTVWebLinks.imprint)
                }
            }
        }
    }

    // MARK: - Bausteine

    @ViewBuilder
    private func block(title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text(title)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// **Jede Karte ist fokussierbar, und das ist keine Kosmetik** (Gerätebefund 2026-09-04):
    /// Auf tvOS bewegt sich ein Scrollbereich nur, wenn der Fokus wandert. Vorher war auf dieser
    /// Seite einzig die Lizenz-Zeile fokussierbar — die Seite stand fest, und Nutzungsbedingungen,
    /// Datenschutz und Impressum waren mit der Fernbedienung schlicht nicht zu erreichen. Bei
    /// Pflichtangaben ist das kein Schönheitsfehler.
    private func card(@ViewBuilder content: () -> some View) -> some View {
        TVReadingBlock(colorScheme: colorScheme) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Spacing.s24)
                .padding(.trailing, Spacing.s16)
        }
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
    }

    private func bodyText(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footnoteText(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Überladung für rohe Adressen — sie werden nicht übersetzt und dürfen deshalb nicht als
    /// `LocalizedStringKey` durch die Tabelle laufen (ein fehlender Eintrag zeigte sonst den
    /// Schlüssel statt der Adresse).
    private func footnoteText(_ value: String) -> some View {
        Text(value)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
