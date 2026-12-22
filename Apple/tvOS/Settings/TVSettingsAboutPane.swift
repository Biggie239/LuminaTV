import SwiftUI
import IPTVDesignSystem

/// Über-Pane des tvOS-Split-Views (B-525 Task 4, Handoff „Bereichs-Panes → Über (2c)",
/// aufgeräumt in B-751): Zeilen Datenschutz / Support / Bewerten und Version (normale Schrift, einzeilig). Ersetzt den
/// `.about`-Platzhalter in `TVSettingsSplitView.paneContent(for:)`.
///
/// Wiederverwendet `QRCodeImage.make(from:)` und `LuminaTVWebLinks.privacy`/`.support` (B-514,
/// definiert in `SettingsAboutSection.swift`) sowie den geteilten `AppVersionLabel`-Helfer
/// (B-525 Task 4). Anders als das iOS-Pendant (Browser) rendert die
/// QR-Karte hier DIREKT im Pane, rechts neben der Zeilen-Spalte (Handoff-Notiz „2c: QR erst nach
/// Klick/Fokus statt immer sichtbar"): Fokussiert der Nutzer eine der QR-Zeilen mit der
/// Fernbedienung, tauscht die Karte synchron auf deren Ziel — kein Modal, kein Push. Verlässt der
/// Fokus die Pane wieder (z. B. Fernbedienung zurück zur Rail, `focusedQRRow` wird `nil`), bleibt
/// die weiterhin sichtbare Karte auf ihrer zuletzt fokussierten Zeile stehen (nachgeführt über
/// `.onChange`), statt auf den Default zurückzuspringen.
///
/// B-751: Die Zeilen tragen keinen Zusatz „QR zeigen ›" — der Code rechts ist ohnehin sichtbar,
/// sie bleiben aber fokussierbar, damit er mitwechselt. Die Karte zeigt den Code und
/// „Mit dem iPhone scannen", ohne die ausgeschriebene Adresse (sie brach um, der Code trägt sie
/// schon). VoiceOver bekommt die Adresse weiter als `accessibilityValue`.
struct TVSettingsAboutPane: View {
    /// Die QR-fähigen Zeilen — „Version" hat keine, bleibt reiner Info-Text.
    private enum QRRow: Hashable {
        case privacy
        case support
        case review

        var title: LocalizedStringKey {
            switch self {
            case .privacy: "Datenschutz"
            case .support: "Support"
            case .review: "LuminaTV bewerten"
            }
        }

        var urlString: String {
            switch self {
            case .privacy: LuminaTVWebLinks.privacy
            case .support: LuminaTVWebLinks.support
            case .review: LuminaTVWebLinks.appStoreReview
            }
        }
    }

    /// B-789: Drill-in zu den rechtlichen Hinweisen. Die Registrierung liegt an der Shell
    /// (`TVSettingsSplitView`, B-412-Muster) — dieses Pane hängt sie nur an den Pfad an.
    let navigate: (TVSettingsRoute) -> Void

    @Environment(\.colorScheme) private var colorScheme
    /// Spiegelt den system-geführten Fernbedienungs-Fokus der QR-Zeilen — die eigentliche
    /// Grundlage für „Fokus rendert die Karte" (Handoff). Simulator-untestbar (kein Fokus-Engine-
    /// Verhalten ohne echte Fernbedienung), siehe Task-Report.
    @FocusState private var focusedQRRow: QRRow?
    /// Zuletzt aktive QR-Zeile — welche Karte gezeigt wird, solange `focusedQRRow` `nil` ist:
    /// beim allerersten Erscheinen (Start „Datenschutz", Handoff-Markup zeigt sie initial) UND —
    /// entscheidend — nach jedem Fokusverlust der Pane (Fernbedienung zurück zur Rail setzt
    /// `focusedQRRow` auf `nil`). Wird deshalb NICHT nur beim Tippen, sondern bei JEDEM
    /// nicht-`nil`-Fokuswechsel nachgeführt (`.onChange` unten): sonst spränge die weiterhin
    /// sichtbare Karte beim Verlassen der Pane unbemerkt auf den stehengebliebenen Default zurück
    /// (B-525).
    @State private var lastActivatedQRRow: QRRow = .privacy

    // raster-ausnahme: Breite der QR-Karte, damit der Code samt Ruhezone und „Mit dem iPhone scannen“ hineinpasst
    private static let qrCardWidth: CGFloat = 380
    // raster-ausnahme: Pixelmaß des QR-Codes (Kantenlänge des Bilds, kein Abstand)
    private static let qrDimension: CGFloat = 200

    private var displayedQRRow: QRRow {
        focusedQRRow ?? lastActivatedQRRow
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                sectionCaption
                HStack(alignment: .top, spacing: Spacing.s24) {
                    VStack(spacing: Spacing.s16) {
                        qrRow(.privacy)
                        qrRow(.support)
                        qrRow(.review)
                        legalNoticesRow
                        diagnosticsRow
                        versionRow
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    qrCard(for: displayedQRRow)
                        .frame(width: Self.qrCardWidth)
                }
            }
            // Der Innenabstand bleibt, obwohl der Fokus seit B-754 nicht mehr anhebt: Er haelt die
            // QR-Zeilen samt Fokusrand innerhalb der ScrollView, statt sie am Pane-Rand
            // anzuschneiden. Ob er in dieser Hoehe noch noetig ist, klaert die Geraeteabnahme.
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Führt die zuletzt fokussierte QR-Zeile nach, damit die Karte nach Fokusverlust (zurück
        // zur Rail → `focusedQRRow == nil`) auf ihrem letzten Ziel stehen bleibt statt auf den
        // Default zurückzuspringen. Nur nicht-`nil`-Wechsel übernehmen; `nil` (= Fokus hat die
        // Pane verlassen) lässt den letzten Wert bewusst unangetastet.
        .onChange(of: focusedQRRow) { _, newValue in
            if let newValue { lastActivatedQRRow = newValue }
        }
    }

    /// Section-Caption „ÜBER LUMINATV" — Rolle `small` mit Sperrung, Versalien, wie in den übrigen
    /// Bereichs-Panes (Schablone `TVSettingsResetPane`, R10b-5b).
    private var sectionCaption: some View {
        Text("Über LuminaTV")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    private func qrRow(_ row: QRRow) -> some View {
        Button {
            // Explizite Aktivierung (Tap/VoiceOver-Doppeltipp) setzt die Karte zusätzlich direkt —
            // Rückfall für Aktivierungswege, deren Fokus nicht über `focusedQRRow`/`.onChange`
            // läuft. Der reguläre Fernbedienungs-Fokus wird ohnehin schon per `.onChange` nachgeführt.
            lastActivatedQRRow = row
        } label: {
            HStack {
                Text(row.title)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer()
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .tvActionRowButtonStyle()
        .focused($focusedQRRow, equals: row)
        .accessibilityLabel(Text(row.title))
        .accessibilityHint(Text("Zeigt einen QR-Code zum Öffnen auf dem iPhone in dieser Ansicht."))
    }

    /// B-789: Einstieg in die rechtlichen Hinweise. Anders als die QR-Zeilen darüber
    /// führt sie auf eine echte Seite in der App — die Texte stehen dort, nicht im Netz; nur die
    /// vollständige Datenschutzerklärung bleibt dort ein QR-Code.
    private var legalNoticesRow: some View {
        Button {
            navigate(.legalNotices)
        } label: {
            HStack {
                Text(LegalNoticesText.entryRowTitle)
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
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(LegalNoticesText.entryRowTitle))
        .accessibilityHint(Text(LegalNoticesText.entryRowHint))
    }

    /// „Diagnoseberichte"-Zeile (B-769): reiner Info-Text wie `versionRow`, kein Button — tvOS
    /// hat kein Share-Sheet-System, deshalb bleibt es bei Anzahl und Datum des letzten Berichts
    /// (Nutzerentscheid 2026-09-02). Anders als beim iOS-Pendant heißt die Zeile hier nicht
    /// „…teilen": Es gibt nichts zu teilen, die Beschriftung würde eine Aktion versprechen, die
    /// es nicht gibt.
    private var diagnosticsRow: some View {
        let summary = DiagnosticReportsSummary.current()
        return HStack {
            Text("Diagnoseberichte")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                // Der Titel behält seine Breite; der Wert rechts schrumpft statt umzubrechen (E8, S3).
                .layoutPriority(1)
            Spacer()
            Text(diagnosticsValueText(summary))
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        .accessibilityElement(children: .combine)
    }

    private func diagnosticsValueText(_ summary: DiagnosticReportsSummary) -> String {
        guard summary.count > 0, let latest = summary.latestDate else {
            return String(localized: "Keine Berichte")
        }
        return String(
            localized: "\(summary.count.formatted()), zuletzt \(latest.formatted(date: .abbreviated, time: .shortened))"
        )
    }

    /// Version-Zeile (einzeilig, kein Umbruch; E8) — reiner Info-Text, kein Button.
    private var versionRow: some View {
        HStack {
            Text("Version")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Spacer()
            Text(AppVersionLabel.current())
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        .accessibilityElement(children: .combine)
    }

    /// Inline-QR-Karte (Handoff „Über (2c)", B-751): Die Karte folgt dem Erscheinungsbild wie die
    /// Zeilen daneben. Hell bleibt nur die Ruhezone direkt hinter dem Code — ein iPhone liest
    /// schwarze Module auf hellem Grund zuverlässig; eine volle cremefarbene Karte im Dunkelmodus
    /// wäre dafür unnötig groß.
    private func qrCard(for row: QRRow) -> some View {
        VStack(spacing: Spacing.s16) {
            if let image = QRCodeImage.make(from: row.urlString, dimension: Self.qrDimension) {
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

            // B-751: ohne ausgeschriebene Adresse, der Code trägt sie schon.
            Text("Mit dem iPhone scannen")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("QR-Code zum Öffnen auf dem iPhone"))
        .accessibilityValue(Text(row.urlString))
    }
}
