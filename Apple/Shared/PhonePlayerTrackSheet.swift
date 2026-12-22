#if os(iOS)
import IPTVDesignSystem
import IPTVPlayback
import SwiftUI

/// 11b-Glass-Sheet (iPhone/iPad, VLC-Pfad, B-533⑤ Task 2, Handoff „LuminaTV iPhone Player" #11b):
/// löst das bisherige System-`Menu` (`VLCPlayerControls.trackMenu`, B-533⑤ Task 1) restlos ab.
/// Rechts angedockter Glass-Streifen (340 pt, volle Höhe) über dem weiterlaufenden Video — zwei
/// Spalten AUDIO/UNTERTITEL mit Häkchen auf der aktiven Zeile, Auswahl schließt NICHT automatisch
/// (Mock zeigt das Sheet nach der Auswahl weiter offen), X UND Tap außerhalb schließen.
///
/// Reine Anzeige + Interaktions-Callbacks (Muster `TVPlayerTrackPanel`, B-533④ Task 4): die
/// Engine-Calls (`setAudioTrack`/`setSubtitleTrack`) und der Sheet-Zustand selbst
/// (`VLCPlayerControls.isTrackSheetOpen`) bleiben Host-Zustand — dieser Typ kennt weder Engine noch
/// Auto-Hide-Timer, nur Werte + Closures.
struct PhonePlayerTrackSheet: View {
    let audioTracks: [MediaTrackChoice]
    let subtitleTracks: [MediaTrackChoice]
    let currentAudioSelection: TrackSelection
    let currentSubtitleSelection: TrackSelection
    let onSelectAudio: (MediaTrackChoice) -> Void
    /// `nil` = „Aus" (s. `VLCPlaybackEngine.setSubtitleTrack`).
    let onSelectSubtitle: (MediaTrackChoice?) -> Void
    /// B-669: aktuelles Wiedergabetempo.
    let currentRate: PlaybackRateChoice
    /// `nil` blendet den Tempo-Abschnitt aus — so ist bei Live gar nichts erst da, statt einen
    /// Regler zu zeigen, der nichts bewirkt.
    let onSelectRate: ((PlaybackRateChoice) -> Void)?
    let onClose: () -> Void

    /// Schriftrollen statt fester Größen (R9-3): Alle Texte wachsen mit Dynamic Type (Rollen hängen an Textstilen),
    /// das abgelöste System-`Menu` skalierte ebenso. Reine Icon-Glyphen (X, Häkchen) bleiben Steueranzeigen.
    ///
    /// Feste Breite der Blätter (340 pt, Handoff #11b) — der Wert steht in `PlayerChromeMetrics.sheetWidth`; der Name
    /// bleibt, weil die beiden anderen Blätter ihn lesen.
    static let width: CGFloat = PlayerChromeMetrics.sheetWidth

    private static var rowSpacing: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // Mindestbreite einer Tempostufe im umbrechenden Raster. Wächst mit der Schrift, damit bei großer Schrift weniger,
    // dafür lesbare Stufen je Reihe stehen (statt „0…“).
    // raster-ausnahme: Mindestbreite einer Tempostufe im Raster (B-669), wächst mit der Schrift, kein Layoutabstand
    @ScaledMetric(relativeTo: .footnote) private var rateChipMinimumWidth: CGFloat = 64

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            sheetContent
                .frame(width: Self.width)
                .frame(maxHeight: .infinity)
                .designMeasured("player.sheet")
                .background(sheetBackground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        // Sheet als eigener VoiceOver-Container (Task-Vorgabe) statt Fragment der restlichen
        // Overlay-Hierarchie — Zeilen bleiben einzeln navigierbar (`.contain`, kein `.combine`).
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Hintergrund

private extension PhonePlayerTrackSheet {
    /// Durchscheinendes Schwarz **ohne Weichzeichner** (N5, wie die Senderliste seit 2026-08-24); Deckung und
    /// Rechentest über weißem Bild stehen in `PlayerChromePalette`.
    ///
    /// B-845: Mit „Transparenz reduzieren" oder „Kontrast erhöhen" deckend schwarz. Die 78-%-Tönung passt sich nicht
    /// selbst an: Über hellem Video kamen die Spaltenköpfe mit dem alten Braun nur auf rund 3,9:1.
    var sheetBackground: some View {
        PlayerSheetBackdrop()
    }
}

/// Grund der drei Blätter (Wiedergabe, Sender, Sendungs-Info): eine Fläche, ein Ort für die beiden Einstellungen
/// „Transparenz reduzieren" und „Kontrast erhöhen" (R9-3, Fassung 2 F3: auch die Senderliste hat sie jetzt).
struct PlayerSheetBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Rectangle()
            .fill(PlayerChromePalette.sheetBackdrop(
                reduceTransparency: reduceTransparency, increasedContrast: colorSchemeContrast == .increased
            ))
            .ignoresSafeArea()
    }
}

/// Runder Schließen-Knopf im Kopf der Blätter: sichtbar 32, Trefferfläche 44. Fläche und Symbol aus der Palette,
/// Symbol als Steueranzeige in festem Rahmen (kein Lesetext).
struct PlayerSheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(.footnote, weight: .bold))
                .dynamicTypeSize(.large)
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .frame(width: PlayerChromeMetrics.sheetCloseDiameter, height: PlayerChromeMetrics.sheetCloseDiameter)
                .background(PlayerChromePalette.controlFill, in: Circle())
                .designMeasured("player.sheet.closeGlyph")
        }
        .buttonStyle(.plain)
        .frame(width: PlayerChromeMetrics.sheetTouchTarget, height: PlayerChromeMetrics.sheetTouchTarget)
        .contentShape(Rectangle())
        .designMeasured("player.sheet.close")
        .accessibilityLabel(Text("Schließen"))
    }
}

// MARK: - Inhalt

private extension PhonePlayerTrackSheet {
    var sheetContent: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            header
            // Scrollbarer Container statt festem VStack — bei vielen Audio-/Untertitel-
            // Spuren ODER großer Dynamic-Type-Größe können die Zeilen sonst über den 340-pt-Sheet-Rand
            // hinauslaufen und unerreichbar werden (das abgelöste System-`Menu` scrollte automatisch).
            // `.basedOnSize`: kein Leer-Bounce, solange die Spuren ohnehin ins Sheet passen.
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s24) {
                    columns
                    speedSection
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // Oberer Abstand zur Statusleiste (Handoff `padding:56px 24px 22px`), Innenrand 24.
        .padding(.top, PlayerChromeMetrics.sheetTopInset)
        .padding(.horizontal, PlayerChromeMetrics.sheetEdge)
        .padding(.bottom, PlayerChromeMetrics.sheetEdge)
    }

    var header: some View {
        HStack {
            // B-669: „Einstellungen" statt „Audio & Untertitel" — seit dem Tempo-Abschnitt trägt
            // der alte Name nicht mehr, und weitere Abschnitte passen ohne erneute Umbenennung
            // hinein (Entscheid des Users, 2026-08-07). B-881 / DES-0015: „Wiedergabe" wie die
            // Pille, die das Blatt öffnet; „Einstellungen" meint sonst die App-Einstellungen.
            Text("Wiedergabe")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(PlayerChromePalette.textPrimary)
                // Bei Bedienungshilfe-Schrift darf der Titel umbrechen statt abgeschnitten zu werden (Titel sichtbar).
                .lineLimit(2)
                .designMeasured("player.sheet.title")
            Spacer(minLength: Spacing.s12)
            PlayerSheetCloseButton(action: onClose)
        }
    }

    var columns: some View {
        HStack(alignment: .top, spacing: PlayerChromeMetrics.sheetColumnGap) {
            column(header: "Audio") { audioRows }
            column(header: "Untertitel") { subtitleRows }
        }
    }

    func column<Content: View>(header title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text(title)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(PlayerChromePalette.textSecondary)
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    var audioRows: some View {
        if audioTracks.isEmpty {
            emptyRow(String(localized: "Keine Tonspuren verfügbar"))
        } else {
            ForEach(audioTracks) { track in
                row(name: track.name, isActive: currentAudioSelection == .track(track.id)) {
                    onSelectAudio(track)
                }
            }
        }
    }

    /// „Aus" ist eine feste erste Zeile (kein `MediaTrackChoice`, wie im bisherigen `Menu` und dem
    /// tvOS-Pendant) — Untertitel abschalten bleibt immer möglich, auch ohne geladene Spuren.
    var subtitleRows: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            row(name: String(localized: "Aus"), isActive: currentSubtitleSelection == .off) {
                onSelectSubtitle(nil)
            }
            ForEach(subtitleTracks) { track in
                row(name: track.name, isActive: currentSubtitleSelection == .track(track.id)) {
                    onSelectSubtitle(track)
                }
            }
        }
    }

    /// Name und Häkchen: nebeneinander, bei Bedienungshilfe-Schrift untereinander.
    var rowLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s4))
            : AnyLayout(HStackLayout(spacing: Spacing.s8))
    }

    func row(name: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Bei Bedienungshilfe-Schrift steht das Häkchen **unter** dem Namen statt daneben: Daneben nähme es dem Namen
            // Breite, und die aktive Zeile kürzte („D…“), während die ungewählte umbricht. So hat der Name in beiden
            // Zeilen dieselbe Breite (`AnyLayout`: dieselben Ansichten, kein `ViewThatFits`).
            rowLayout {
                Text(name)
                    .font(TextRole.description.font)
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .designMeasured("player.sheet.rowText.\(name)")
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: Spacing.s8)
                }
                if isActive {
                    // Amber nur am Häkchen (Zustand nie nur Farbe: Häkchen plus Ansage „ausgewählt").
                    Image(systemName: "checkmark")
                        .font(.system(.footnote, weight: .semibold))
                        .dynamicTypeSize(.large)
                        .foregroundStyle(PlayerChromePalette.checkmark)
                        .designMeasured("player.sheet.rowCheck.\(name)")
                }
            }
            .padding(.horizontal, Spacing.s12)
            // `minHeight` statt fester Höhe: bei großer Dynamic-Type-Größe darf die Zeile wachsen,
            // statt den skalierten Text zu beschneiden. 44 ist zugleich die Trefferhöhe.
            .frame(minHeight: PlayerChromeMetrics.sheetTouchTarget)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: Radius.touch.medium, style: .continuous)
                        .fill(PlayerChromePalette.activeRowGround)
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .designMeasured("player.sheet.row.\(name)")
        // Auswahl-Zustand über den `.isSelected`-VoiceOver-Trait (B-533⑤):
        // VoiceOver sagt „ausgewählt" selbst an — nicht nur über Häkchen und Fläche (Konvention:
        // Zustände nie ausschließlich über Farbe). Ersetzt das frühere Text-Suffix (kein Doppel-Ansage).
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    /// B-669: Tempo als eigener Abschnitt UNTER den beiden Spalten, nicht als dritte Spalte — bei
    /// 340 pt Sheet-Breite bliebe für drei Spalten kein lesbarer Platz. Entfällt bei Live, weil sich
    /// ein laufender Sender nicht schneller abspielen lässt.
    @ViewBuilder
    var speedSection: some View {
        if let onSelectRate {
            VStack(alignment: .leading, spacing: Spacing.s12) {
                Text("Tempo")
                    .font(TextRole.small.font)
                    .tracking(TextRole.smallTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
                // Umbrechendes Raster statt einer Zeile: Bei großen Textgrößen passen sechs Stufen
                // nicht nebeneinander, und ein waagerechtes Scrollen wäre hier nicht auffindbar.
                // Die Chips bringen ihre Trefferhöhe (44) und damit den senkrechten Abstand selbst mit.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: rateChipMinimumWidth), spacing: Spacing.s8)], spacing: 0) {
                    ForEach(PlaybackRateChoice.allCases, id: \.self) { choice in
                        rateChip(choice, onSelect: onSelectRate)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Eine Tempostufe als Leinwand-Chip (kein Amber, kein Glas): gewählt ist die helle Fläche mit dunkler Schrift,
    /// damit der Zustand nicht allein an der Farbe hängt (zusätzlich `.isSelected`).
    func rateChip(_ choice: PlaybackRateChoice, onSelect: @escaping (PlaybackRateChoice) -> Void) -> some View {
        let isActive = choice == currentRate
        return Button { onSelect(choice) } label: {
            Text(choice.label)
                .lineLimit(1)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.leinwandChip(isSelected: isActive))
        .designMeasured("player.sheet.rate.\(choice.label)")
        .accessibilityLabel(Text(choice.accessibilityLabel))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(TextRole.description.font)
            .foregroundStyle(PlayerChromePalette.textSecondary)
            .padding(.vertical, Spacing.s12)
    }
}
#endif
