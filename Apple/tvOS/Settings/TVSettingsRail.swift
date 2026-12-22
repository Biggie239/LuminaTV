import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Bereichs-Rail des tvOS-Einstellungen-Split-Views (B-525, Handoff 1a/1c/2a–2c/5b). Eine
/// Zeile pro `SettingsArea`; ein Tap wechselt ausschließlich den `selectedArea`-Zustand der Shell
/// (kein Push) — das Pane rechts tauscht synchron seinen Inhalt. Die Werte-Chips spiegeln den
/// Zustand aller Bereiche gleichzeitig, die einen haben (Zähler / Ein-Aus / Wert), damit man
/// nichts extra aufklappen muss, um den Gesamtstatus zu sehen. Das sind seit B-729 fünf:
/// Quellen, TMDB, Wiedergabe, Darstellung und iCloud; „Über LuminaTV" hat keinen Zustand.
struct TVSettingsRail: View {
    @Binding var selectedArea: SettingsArea
    @FocusState.Binding var focusedArea: SettingsArea?
    let sourceCount: Int
    let appearanceLabel: LocalizedStringKey
    /// B-905 PR 7b (V-01/V-13): nur bei offenem Schalter sichtbar und mit Zähler belegt.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    var epgOwnSourceCount: Int?
    /// **B-671 (Nutzerentscheid 2026-08-09): Der Wiedergabe-Chip zeigt die Pufferstufe statt einer
    /// Schalter-Zusammenfassung.** Bis dahin fasste er die beiden Schalter zu „Ein"/„Aus"/
    /// „Teilweise" zusammen. Mit der Pufferstufe kam ein dritter Wert dazu, der kein Schalter ist —
    /// ein Wort kann beides nicht ehrlich zusammenfassen, und ein „Teilweise", das drei
    /// verschiedene Dinge meinen kann, sagt nichts mehr. Ein konkreter Wert sagt beim Überfliegen
    /// mehr; dieselbe Bauform wie beim Darstellungs-Bereich.
    ///
    /// **Bewusst in Kauf genommen:** Die beiden Schalter erscheinen dadurch nicht mehr in der
    /// Übersicht. Ihre Zustände stehen eine Fokusbewegung entfernt im Pane selbst.
    ///
    /// **Die Lehre aus B-672 gilt unverändert weiter** — sie war der Grund für den jetzt entfernten
    /// Sammel-Chip: Ein Chip, der die Hälfte seines Bereichs nicht kennt, ist schlimmer als keiner.
    /// Genau daran ist auch diese Änderung zuerst gescheitert: Die Pufferstufe kam dazu, und der
    /// Chip las sie nicht. Wer hier eine vierte Einstellung ergänzt, muss erneut entscheiden, was
    /// der eine Wert dann ehrlich aussagen kann.
    @AppStorage(PlaybackBufferSetting.key) private var bufferLevelRaw = PlaybackBufferLevel.default.rawValue
    /// B-838: Der Such-Chip spiegelt den Schalter „Erwachseneninhalte ausblenden" — gleicher Schlüssel
    /// wie im Pane.
    @AppStorage(AdultSearchFilterSetting.key) private var excludesAdultStored = AdultSearchFilterSetting.defaultValue
    @Environment(CloudKitSyncStatusStore.self) private var syncStatus
    @Environment(ParentalControlModel.self) private var parentalControl

    var body: some View {
        // Mit acht Bereichen ist die Rail 848 pt hoch (8 × 92 pt + 7 × 16 pt). Ohne
        // Scroll-Container ragte die letzte Zeile bis y = 1064,5 von 1080 pt in den Overscan-Rand
        // (sicher bis 1020), und die zu hohe Rail drückte den ganzen Bildschirm unter die Tab-Leiste
        // (Titel bei y ≈ 149). Die ScrollView lässt den Fokus die Rail nachführen; die Zeilen selbst
        // bleiben unverändert. Bewusst OHNE `scrollClipDisabled`: Sonst scrollen die oberen Zeilen
        // über den Titel.
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Spacing.s16) {
                ForEach(SettingsArea.offered(epgSourcesOffered: epgSourcesOffered), id: \.self) { area in
                    TVSettingsRailRow(
                        title: area.title,
                        value: chipValue(for: area),
                        isSelected: selectedArea == area
                    ) {
                        selectedArea = area
                    }
                    .focused($focusedArea, equals: area)
                }
            }
        }
        // Fokusführung Rail ↔ Pane: eigene Fokus-Sektion (Gegenstück sitzt am Pane-Container in
        // `TVSettingsSplitView`), damit die Siri-Remote sauber zwischen den beiden Spalten springt.
        .focusSection()
        // Beim späteren Zurückkehren aus einem Pane oder Drill-in existiert immer ein stabiler
        // Fallback in der Rail. Der Quellen-Leerzustand kann seinen eigenen CTA weiterhin näher
        // an der Fokus-Hierarchie vorfokussieren.
        //
        // B-906 PR E (Sperrprüfung O1, Fokussprung in der Rail): Der Fallback ist der **gewählte** Bereich, nicht fest
        // „Quellen“. `defaultFocus` allein genügt aber nicht — das Protokoll im tvOS-Simulator zeigte: Beim Zurückkehren
        // aus einem Pane (Links) nimmt die Fokus-Engine die geometrisch nächste Zeile (z. B. „Darstellung“), auch mit
        // `defaultFocus` und `prefersDefaultFocus`. Deshalb zieht `onChange` den Fokus beim Betreten der Rail auf die
        // gewählte Zeile; innerhalb der Rail (Hoch/Runter) greift sie nie ein.
        .defaultFocus($focusedArea, selectedArea)
        .onChange(of: focusedArea) { old, new in
            if old == nil, let new, new != selectedArea { focusedArea = selectedArea }
        }
    }

    private func chipValue(for area: SettingsArea) -> TVSettingsRailRow.Value {
        switch area {
        case .sources:
            .counter(sourceCount)
        case .tvProgramme:
            epgOwnSourceCount.map { .counter($0) } ?? .none
        case .library:
            // B-908 P7-2: Die Mediathek bündelt Schalter, Bereiche und Zeilen mit eigenen Seiten. Ein Chip kennte
            // nur einen Teil davon (Lehre B-672) — es gibt keinen einen Zustand zu spiegeln.
            .none
        case .search:
            .toggle(excludesAdultStored)
        case .playback:
            .text(Self.bufferChipLabel(for: PlaybackBufferLevel(rawValue: bufferLevelRaw) ?? .default))
        case .appearance:
            .text(appearanceLabel)
        case .iCloud:
            iCloudChipValue
        case .parentalControl:
            parentalChipValue
        case .about, .reset:
            .none
        }
    }

    private var iCloudChipValue: TVSettingsRailRow.Value {
        // Bewusst DIESELBEN Wörter wie im Pane daneben (Nutzerentscheid 2026-08-18):
        // Rail und Pane sind gleichzeitig sichtbar, zwei Vokabeln für einen Zustand
        // lesen sich als zwei Aussagen. B-729: Maßgeblich ist der WIRKSAME Modus.
        CloudKitSyncPreference.shared.activeSyncEnabled()
            ? .text(CloudKitAccountStatusText.label(for: syncStatus.accountStatus))
            : .toggle(false)
    }

    private var parentalChipValue: TVSettingsRailRow.Value {
        // Ein/Aus = ob eine PIN eingerichtet ist. Solange der Speicher nicht gelesen oder nicht
        // lesbar ist, gibt es keinen Zustand zu spiegeln — ein „Aus" wäre hier gelogen.
        parentalControl.isLoaded && parentalControl.session != .unavailable
            ? .toggle(parentalControl.hasPIN) : .none
    }

    /// **Kurzform, und zwar aus einem gemessenen Grund:** Der Bereichsname hat in dieser Zeile
    /// Layout-Vorrang, der Wert-Chip weicht bei Bedarf (siehe `TVSettingsRailRow`-Doku — im
    /// Gerätetest zu B-525 schnitt ein zu breiter Chip dem Label den Platz weg). „Stabil bei
    /// schwachem Netz" gehört deshalb ins Pane, nicht in den Chip.
    ///
    /// Die Langform steht in `TVSettingsPlaybackPane.label(for:)` und bleibt die Beschriftung der
    /// Auswahl selbst; hier steht nur ihre Abkürzung.
    static func bufferChipLabel(for level: PlaybackBufferLevel) -> LocalizedStringKey {
        switch level {
        case .fastStart: "Schnell"
        case .standard: "Standard"
        case .stable: "Stabil"
        }
    }
}

/// Eine Rail-Zeile mit den drei Handoff-Zuständen: fokussiert (Ring aus dem Hausstil über
/// `leinwandFocusableButtonStyle`), gewählt-ohne-Fokus (`chipFill`, weil der Fokus gerade rechts im
/// Pane liegt) und ruhend (`elevatedBackground`).
///
/// B-754: Der frühere Text nannte hier `.borderless` und schrieb Weiß, Skalierung und Schatten
/// dem System zu. Beides stimmte nicht — die Zeile lief schon vorher über den Hausstil, und der
/// zeichnete diese Optik selbst. Seit B-754 zeichnet er nur noch den Ring.
private struct TVSettingsRailRow: View {
    enum Value {
        /// Zähler-Pille (Quellen-Bereich).
        case counter(Int)
        /// „Ein" (neutral, mit Häkchen) / „Aus" (Sekundärfarbe, ohne Symbol) — TMDB-Bereich.
        case toggle(Bool)
        /// Freier Wert in Sekundärfarbe (Darstellung-Bereich: „System"/„Hell"/„Dunkel").
        case text(LocalizedStringKey)
        /// Kein Chip (Über-Bereich hat keinen gerätelokalen Zustand zum Spiegeln).
        case none

        /// Gemeinsamer Basiswert (ungestylt) für Chip-Darstellung UND VoiceOver-Value — EINE
        /// Pflegestelle für die Wert-Texte inkl. der „Ein"/„Aus"-Literale, damit sichtbarer
        /// Chip und Ansage nicht auseinanderlaufen können. `nil` = kein Wert (kein Chip / leere
        /// VoiceOver-Value).
        var chipText: Text? {
            switch self {
            case .counter(let count): Text("\(count.formatted())")
            case .toggle(let isOn): Text(isOn ? "Ein" : "Aus")
            case .text(let label): Text(label)
            case .none: nil
            }
        }
    }

    let title: LocalizedStringKey
    let value: Value
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// Zeilenhöhe: Acht Bereiche samt Abständen müssen in die Rail passen, ohne in den Overscan-Rand zu
    /// ragen (siehe `TVSettingsRail.body`); eine Skalenstufe (96) ließe das nicht zu.
    private static let rowHeight: CGFloat = 92 // raster-ausnahme: Rail-Höhe vor Overscan

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s12) {
                Text(title)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    // Der Bereichsname (z. B. „TMDB-Anreicherung") ist bei 480 pt Rail-Breite +
                    // 32 pt Innenabstand knapp bemessen (Gerätetest/Screenshot B-525 Task 1: ohne
                    // diese Priorität schnitt der Wert-Chip dem Label Platz weg und ließ es
                    // trunkieren). Priorität stellt sicher, dass der Label-Text zuerst seinen
                    // vollen Platz bekommt — nur der (kurze) Wert-Chip weicht bei Bedarf.
                    .layoutPriority(1)
                Spacer(minLength: Spacing.s8)
                valueChip
            }
            .padding(.horizontal, Spacing.s32)
            .frame(height: Self.rowHeight)
            .frame(maxWidth: .infinity)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .leinwandFocusableButtonStyle()
        // Zeile als EIN VoiceOver-Element: expliziter Titel als Label + Chip-Text als Value.
        // Ohne den expliziten Label würde SwiftUI Titel UND Chip-Text in den Button-Label
        // aggregieren und den Wert über `accessibilityValue` zusätzlich doppelt ansagen.
        // Zustand nie nur über Farbe: Auswahl zusätzlich als Trait.
        .accessibilityLabel(Text(title))
        .accessibilityValue(value.chipText ?? Text(""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var rowBackground: Color {
        isSelected ? DesignTokens.chipFill(for: colorScheme) : DesignTokens.elevatedBackground(for: colorScheme)
    }

    /// Der Wert-Text kommt aus `value.chipText` (einzige Pflegestelle); hier wird nur noch der
    /// Stil je Fall gewählt. Die Zähler-Pille liegt bewusst auf `background(for:)` statt
    /// `chipFill`: im gewählt-ohne-Fokus-Zustand ist die Zeile selbst `chipFill`, ein Chip in
    /// derselben Farbe verschwände dort. `background` ist sowohl von der ruhenden
    /// Zeile (`elevatedBackground`) als auch von der gewählten Zeile (`chipFill`) abgesetzt — die
    /// Pille bleibt so in allen drei Zeilen-Zuständen als eingesenkter Zähler erkennbar.
    @ViewBuilder
    private var valueChip: some View {
        switch value {
        case .counter:
            styledChipText
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.horizontal, Spacing.s16)
                .padding(.vertical, Spacing.s8)
                .background(DesignTokens.background(for: colorScheme), in: Capsule())
        case .toggle(let isOn):
            // E6 (B-898 R10b-6): „Ein“ ist neutral — Häkchen plus Text in Primärtext statt Amber; „Aus“
            // bleibt Text sekundär ohne Symbol. Der Zustand hängt nie nur an der Farbe.
            HStack(spacing: Spacing.s8) {
                if isOn {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
                styledChipText
            }
            .font(TextRole.lineTitle.font)
            .foregroundStyle(isOn ? DesignTokens.primaryText(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme))
        case .text:
            styledChipText
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        case .none:
            EmptyView()
        }
    }

    /// Einheitliche Chip-Schrift; Text/Fallback aus `value.chipText` (keine Wert-Literale hier).
    private var styledChipText: some View {
        (value.chipText ?? Text(""))
            .font(TextRole.lineTitle.font)
    }
}
