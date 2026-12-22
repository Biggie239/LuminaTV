#if os(tvOS)
import IPTVDesignSystem
import IPTVPlayback
import SwiftUI

// Ausgelagert aus `TVPlayerPanels.swift` (Datei-Längen-Gate): Das Track-Panel ist ein
// eigenständiger Bildschirm mit eigenem Fokusmodell und wuchs mit der Tempo-Spalte (B-669)
// über die Grenze. Reine Verschiebung — Verhalten unverändert, nur die Tempo-Spalte kommt neu
// hinzu. Die Zugriffsebene der Extension ist `fileprivate`→intern gewandert, weil `private`
// je Datei gilt (SE-0169) — mit dem Panel ist die Extension mitgewandert und bleibt deshalb
// `private`.
// MARK: - Track-Panel

// „Wiedergabe": Spalten TONSPUR / UNTERTITEL / TEMPO, aktive Zeile mit neutralem Grund und Häkchen in Amber (R9-4)
/// (Handoff-Vorgabe, identisch zum iOS-`trackMenu` in `VLCPlayerControls`). Reine Anzeige der vom
/// Aufrufer bereits (frisch, s. `refreshTracks()`) gelesenen Listen — ruft bei Auswahl nur die
/// übergebenen Closures, fasst `VLCPlaybackEngine` selbst nicht an (harte Grenze der Task).
struct TVPlayerTrackPanel: View {
    let audioTracks: [MediaTrackChoice]
    let subtitleTracks: [MediaTrackChoice]
    let currentAudioSelection: TrackSelection
    let currentSubtitleSelection: TrackSelection
    let onSelectAudio: (MediaTrackChoice) -> Void
    /// `nil` = „Aus" (s. `VLCPlaybackEngine.setSubtitleTrack`).
    let onSelectSubtitle: (MediaTrackChoice?) -> Void
    /// B-669: aktuelles Wiedergabetempo.
    let currentRate: PlaybackRateChoice
    /// `nil` blendet die Tempo-Spalte aus — bei Live gibt es nichts zu beschleunigen.
    let onSelectRate: ((PlaybackRateChoice) -> Void)?
    let onClose: () -> Void

    // `fileprivate` statt `private`: `row(...)` unten sitzt in einer `private extension`
    // (default-Zugriff dort ist `fileprivate`, SE-0169) und nimmt `Row` als Parameter — ein
    // `private` Typ wäre dafür zu eng (die Funktion dürfte den Typ sonst nicht referenzieren).
    fileprivate enum Row: Hashable {
        case audio(String)
        case subtitleOff
        case subtitle(String)
        case rate(PlaybackRateChoice)
    }

    @FocusState private var focusedRow: Row?

    var body: some View {
        TVPlayerPanelBackdrop {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                header
                HStack(alignment: .top, spacing: PlayerChromeMetrics.tvPanelColumnGap) {
                    column(title: "Tonspur") { audioColumn }
                    column(title: "Untertitel") { subtitleColumn }
                    if let onSelectRate {
                        column(title: "Tempo") { rateColumn(onSelect: onSelectRate) }
                    }
                }
            }
            .padding(PlayerChromeMetrics.tvPanelPadding)
            .frame(maxWidth: PlayerChromeMetrics.tvTrackPanelMaxWidth)
            .iptvGlass(.regular, in: .rect(cornerRadius: Radius.current.surface))
        }
        .onExitCommand(perform: onClose)
        .focusSection()
        // „Aus" ist immer vorhanden (s. `subtitleColumn`) — garantiert ein gültiges Fokus-Ziel,
        // auch ohne aktive/geladene Spuren (nie null fokussierbare Elemente).
        .defaultFocus($focusedRow, initialFocusRow)
        .onAppear { focusedRow = initialFocusRow }
    }

    private var initialFocusRow: Row {
        if let audioID = currentAudioSelection.trackID, audioTracks.contains(where: { $0.id == audioID }) {
            return .audio(audioID)
        }
        if let subtitleID = currentSubtitleSelection.trackID, subtitleTracks.contains(where: { $0.id == subtitleID }) {
            return .subtitle(subtitleID)
        }
        return .subtitleOff
    }
}

private extension TVPlayerTrackPanel {
    var header: some View {
        // B-669: umbenannt wie das iPhone-Pendant — seit der Tempo-Spalte trägt „Audio & Untertitel"
        // nicht mehr (Entscheid des Users, 2026-08-07). B-881: „Wiedergabe" wie der Knopf davor.
        Text("Wiedergabe")
            .font(TextRole.rowTitle.font)
            .foregroundStyle(PlayerChromePalette.textPrimary)
    }

    @ViewBuilder
    var audioColumn: some View {
        if audioTracks.isEmpty {
            emptyRow(String(localized: "Keine Tonspuren verfügbar"))
        } else {
            ForEach(audioTracks) { track in
                row(name: track.name, isActive: currentAudioSelection == .track(track.id), focus: .audio(track.id)) {
                    onSelectAudio(track)
                }
            }
        }
    }

    /// „Aus" ist eine feste erste Zeile (kein `MediaTrackChoice`, wie im iOS-Pendant) — Untertitel
    /// abschalten ist immer möglich, auch ohne geladene Spuren.
    var subtitleColumn: some View {
        VStack(alignment: .leading, spacing: PlayerChromeMetrics.tvPanelRowGap) {
            row(name: String(localized: "Aus"), isActive: currentSubtitleSelection == .off, focus: .subtitleOff) {
                onSelectSubtitle(nil)
            }
            ForEach(subtitleTracks) { track in
                row(name: track.name, isActive: currentSubtitleSelection == .track(track.id), focus: .subtitle(track.id)) {
                    onSelectSubtitle(track)
                }
            }
        }
    }

    /// B-669: dritte Spalte, gleiche Zeilenoptik wie Ton und Untertitel — auf der Apple TV ist Platz
    /// dafür, anders als im 340 pt schmalen Blatt auf dem iPhone.
    func rateColumn(onSelect: @escaping (PlaybackRateChoice) -> Void) -> some View {
        VStack(alignment: .leading, spacing: PlayerChromeMetrics.tvPanelRowGap) {
            ForEach(PlaybackRateChoice.allCases, id: \.self) { choice in
                row(
                    name: choice.label, isActive: choice == currentRate, focus: .rate(choice),
                    accessibilityName: choice.accessibilityLabel
                ) {
                    onSelect(choice)
                }
            }
        }
    }

    /// Spaltenkopf in der Rolle „Klein“ (25, halbfett, Versalien, gesperrt), Text sekundär (R9-4; vorher 20 pt).
    func column<Content: View>(title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text(title)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(PlayerChromePalette.textSecondary)
                .textCase(.uppercase)
            VStack(alignment: .leading, spacing: PlayerChromeMetrics.tvPanelRowGap) {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `accessibilityName` weicht nur dort vom sichtbaren Text ab, wo dieser nicht vorlesbar ist —
    /// beim Tempo, dessen „×" kein Vorleseprogramm sinnvoll ausspricht (B-669).
    func row(
        name: String, isActive: Bool, focus: Row, accessibilityName: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let insets = PlayerChromeMetrics.tvPanelRowInsets
        let shape = RoundedRectangle(cornerRadius: Radius.current.medium, style: .continuous)
        return Button(action: action) {
            HStack(spacing: Spacing.s16) {
                Text(name)
                    .font(TextRole.body.font.weight(isActive ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: Spacing.s12)
                if isActive {
                    // Häkchen in Amber (R9-4); der Zustand steht zusätzlich in der Ansage („…, aktiv“).
                    Image(systemName: "checkmark")
                        .font(TextRole.meta.font.weight(.bold))
                        .foregroundStyle(PlayerChromePalette.checkmark)
                }
            }
            .foregroundStyle(PlayerChromePalette.textPrimary)
            .padding(.horizontal, insets.horizontal)
            .padding(.vertical, insets.vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Aktive Zeile: neutraler Grund (Fläche 2 des dunklen Modus, opak) statt Amber-Fläche; der Fokus ist der Ring.
            .background(isActive ? PlayerChromePalette.activeRowGround : Color.clear, in: shape)
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: Radius.current.medium))
        .focused($focusedRow, equals: focus)
        // Aktiv-Status als TEXT in der Accessibility-Ansage, nicht nur über die Amber-Fläche
        // (Konvention: Zustände nie ausschließlich über Farbe vermitteln).
        .accessibilityLabel(Text(spokenLabel(name: accessibilityName ?? name, isActive: isActive)))
    }

    func spokenLabel(name: String, isActive: Bool) -> String {
        isActive ? String(localized: "\(String(name)), aktiv") : name
    }

    func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(PlayerChromePalette.textSecondary)
            .padding(.vertical, PlayerChromeMetrics.tvPanelRowInsets.vertical)
    }
}

#endif
