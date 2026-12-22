import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// Darstellung-Pane des tvOS-Split-Views (B-525 Task 4, Handoff „Bereichs-Panes → Darstellung
/// (2b)"): drei Auswahl-Zeilen System/Hell/Dunkel mit Accent-Häkchen auf der aktuellen Wahl.
/// Ersetzt den `.appearance`-Platzhalter in `TVSettingsSplitView.paneContent(for:)`.
///
/// Wiederverwendet exakt das Muster aus `SettingsAppearanceSection` (iOS/iPadOS, bleibt laut
/// Auftrag unangetastet): denselben `@AppStorage("appearanceMode")`-Schlüssel und `AppearanceMode`
/// (`allCases`/`label`/`colorScheme`). Die ANWENDUNG der Wahl (`.preferredColorScheme` in
/// `AppEntryView`) bleibt der bestehende globale Mechanismus — dieses Pane schreibt nur den
/// Raw-Wert, identisch zum iOS-Picker. Die Rail-Chip-Wert-Anzeige (Task 1) reagiert automatisch,
/// weil sie denselben `@AppStorage`-Schlüssel liest.
///
/// Mini-Vorschau-Chips (Handoff-Markup 2b): NUR Hell/Dunkel zeigen einen 120×56-Chip (Boden +
/// Accent-Balken des jeweils FESTEN Modus, unabhängig vom aktuell aktiven Erscheinungsbild) — die
/// System-Zeile zeigt stattdessen den Hinweistext „Folgt dem Apple TV", weil „System" keine eigene
/// feste Farbe hat, die sich sinnvoll vorschauen ließe. Das ist 1:1 aus dem Handoff-Markup
/// übernommen (dort hat ausschließlich die System-Zeile keinen Chip).
struct TVSettingsAppearancePane: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppearanceMode.storageKey) private var appearanceModeRaw = AppearanceMode.defaultMode.rawValue
    /// B-882 PR 5: gerätelokale Wahl „Plakat"/„Szenenbild" — derselbe Schlüssel wie auf iPhone und
    /// iPad.
    @AppStorage(ArtworkPresentation.key) private var presentationRaw = ""
    /// Detailseiten getrennt von der Startseite (Nutzerentscheid 2026-11-14).
    @AppStorage(ArtworkPresentation.detailKey) private var detailPresentationRaw = ""

    /// `nil` heißt „noch nicht gemessen" — die Zeile behauptet dann nichts, statt eine Null
    /// zu zeigen, die es so nie gab (B-723).
    @State private var posterCache = PosterDiskCacheStatus()

    /// Größe der Mini-Vorschau (Handoff 2b): Vorschaugrafik, kein Layoutmaß.
    private static let chipSize = CGSize(width: 120, height: 56)

    private var appearanceMode: AppearanceMode {
        AppearanceMode.resolved(fromRawValue: appearanceModeRaw)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                // B-908 P7-2: Die Karte „Bereiche“ (B-877) steht jetzt in der Mediathek.
                sectionCaption
                ForEach(AppearanceMode.allCases) { mode in
                    row(for: mode)
                }
                footnote
                // Solange der Freigabeschalter aus ist, fehlt der Wähler vollständig.
                if ArtworkPresentation.isOffered {
                    presentationSection
                }
                posterCacheRow
            }
            // Der Innenabstand bleibt, obwohl der Fokus seit B-754 nicht mehr anhebt: Er haelt die
            // buendig breiten Karten samt Fokusrand innerhalb der ScrollView, statt sie am Rand
            // anzuschneiden. Ob er in dieser Hoehe noch noetig ist, klaert die Geraeteabnahme.
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Section-Caption „ERSCHEINUNGSBILD" (Handoff-Markup 2b, identischer Stil zu den anderen
    /// Bereichs-Panes: 27/700, letter-spacing 2, Uppercase).
    private var sectionCaption: some View {
        Text("Erscheinungsbild")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// Poster-Speicher auf dem Apple TV (B-723). Ein Knopf statt zweier Elemente: Hier wird
    /// fokussiert, nicht getippt — eine reine Anzeigezeile wäre nicht erreichbar.
    private var posterCacheRow: some View {
        Button {
            Task { await posterCache.clear() }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    Text("Poster-Zwischenspeicher leeren")
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    Text("Gibt den Platz frei. Poster werden beim nächsten Ansehen neu geladen.")
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                Spacer(minLength: Spacing.s12)
                if let occupiedBytes = posterCache.occupiedBytes {
                    Text(occupiedBytes.formatted(.byteCount(style: .file)))
                        .font(TextRole.body.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: Radius.tv.surface))
        .disabled(posterCache.isClearing || posterCache.occupiedBytes == 0)
        .accessibilityValue(posterCacheValue)
        .padding(.top, Spacing.s12)
        .task { await posterCache.refresh() }
    }

    private var posterCacheValue: Text {
        guard let occupiedBytes = posterCache.occupiedBytes else { return Text("Wird ermittelt") }
        return Text(occupiedBytes.formatted(.byteCount(style: .file)))
    }

    /// Eine Auswahl-Zeile: Tap schreibt sofort den Raw-Wert (gerätelokal, kein Bestätigungsschritt
    /// — Handoff „Gilt sofort, gerätelokal"). Der Haken sitzt rechtsbündig (N1), davor der Chip bzw.
    /// Hinweistext.
    private func row(for mode: AppearanceMode) -> some View {
        let isSelected = appearanceMode == mode
        return Button {
            appearanceModeRaw = mode.rawValue
        } label: {
            // Zustand nie nur über Farbe (A11y-Vorgabe): Der Haken rechts ist das Signal (N1/N6).
            TVSelectionRowLabel(title: Text(mode.label), isSelected: isSelected) {
                trailingContent(for: mode)
            }
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(mode.label))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        .accessibilityHint(Text("Setzt das Erscheinungsbild sofort auf diesem Apple TV."))
    }

    /// Hell/Dunkel zeigen den Mini-Vorschau-Chip in der FESTEN Palette des jeweiligen Modus
    /// (`mode.colorScheme` ist für beide nicht-`nil`); System zeigt den erklärenden Hinweistext,
    /// weil es keine eigene feste Palette hat (folgt dem Gerät).
    @ViewBuilder
    private func trailingContent(for mode: AppearanceMode) -> some View {
        if let fixedScheme = mode.colorScheme {
            previewChip(for: fixedScheme)
        } else {
            Text("Folgt dem Apple TV")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    /// Mini-Vorschau-Chip 120×56 (Handoff-Markup 2b): Boden-Token des Modus als Füllung, dünner
    /// Rand in dessen Accent-Farbe, mittig ein Accent-Balken 64×10 — rein dekorativ, das Häkchen
    /// trägt bereits die A11y-Aussage der Zeile.
    private func previewChip(for scheme: ColorScheme) -> some View {
        RoundedRectangle(cornerRadius: Radius.tv.medium)
            .fill(DesignTokens.background(for: scheme))
            .frame(width: Self.chipSize.width, height: Self.chipSize.height)
            .overlay(
                RoundedRectangle(cornerRadius: Radius.tv.medium)
                    .strokeBorder(DesignTokens.controlOutline(for: colorScheme), lineWidth: Spacing.hairlineTV)
            )
            .overlay(
                Capsule()
                    .fill(DesignTokens.accent(for: scheme))
                    // raster-ausnahme: Balken der Vorschaugrafik (Handoff 2b), kein Layoutmaß
                    .frame(width: 64, height: 10)
            )
            .accessibilityHidden(true)
    }

    // MARK: - Titelbilder (B-882 PR 5)

    private func rawValue(for area: ArtworkPresentation.Area) -> String {
        area == .stage ? presentationRaw : detailPresentationRaw
    }

    private func presentation(for area: ArtworkPresentation.Area) -> ArtworkPresentationStyle {
        let raw = rawValue(for: area)
        // Apple TV bietet „Automatisch“ nicht an (Nutzerentscheid 2026-11-24): fester Kontext.
        return ArtworkPresentation.style(raw: raw, context: .fixed)
    }

    private func choose(_ style: ArtworkPresentationStyle, for area: ArtworkPresentation.Area) {
        switch area {
        case .stage: presentationRaw = style.rawValue
        case .detail: detailPresentationRaw = style.rawValue
        }
    }

    /// Zwei Auswahl-Zeilen wie beim Erscheinungsbild: Tipp schreibt sofort den Rohwert (danach folgt
    /// die Wahl nicht mehr der Vorgabe), Häkchen auf der wirksamen Wahl.
    private var presentationSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text("Titelbilder")
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.top, Spacing.s12)
            ForEach(ArtworkPresentation.Area.allCases, id: \.self) { area in
                Text(area.label)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                ForEach(ArtworkPresentationStyle.allCases, id: \.self) { style in
                    presentationRow(for: style, area: area)
                }
            }
            Text(titleImagesHint)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.top, Spacing.s8)
        }
    }

    /// Hinweis zu den Titelbildern (Wortlaut bleibt bis zur separaten Wortlautentscheidung).
    private var titleImagesHint: LocalizedStringKey {
        "Plakat zeigt Titel im Hochformat. Szenenbild zeigt Querbilder des Anbieters, sonst das Plakat."
    }

    private func presentationRow(for style: ArtworkPresentationStyle, area: ArtworkPresentation.Area) -> some View {
        let isSelected = presentation(for: area) == style
        return Button {
            choose(style, for: area)
        } label: {
            TVSelectionRowLabel(title: Text(style.label), isSelected: isSelected)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text("\(Text(area.label)): \(Text(style.label))"))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        .accessibilityHint(Text("Setzt die Darstellung der Titelbilder auf diesem Apple TV."))
    }

    /// Fußnote (Handoff-Markup 2b, wortgleich): 25 pt, Sekundärfarbe.
    private var footnote: some View {
        Text("Gilt sofort und gerätelokal. „System“ folgt dem Erscheinungsbild dieses Apple TV.")
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s8)
    }
}
