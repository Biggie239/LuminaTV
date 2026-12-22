#if os(tvOS)
import IPTVDesignSystem
import IPTVPlayback
import IPTVPlayerSession
import SwiftUI

/// Zeit-Zeile und Spul-Feedback des tvOS-Player-Overlays.
///
/// B-582: Ausgelagert aus `TVPlayerOverlay.swift`, weil die Datei mit dem Stufen-Abzeichen die
/// SwiftLint-`file_length`-Warnschwelle riss — dasselbe Muster wie `PlayerZapBanner.swift` und
/// `TVSeriesDetailLayout+Episodes.swift`. Reine Verschiebung, kein Verhaltensunterschied.
/// Die Projektdatei wurde dafür von Hand ergänzt, NICHT über XcodeGen: `xcodegen generate`
/// entfernt die eingecheckte CocoaPods-Integration aus dem pbxproj (Projektregel).
extension TVPlayerOverlay {
    /// Zeit links / Restzeit rechts (Monospace, Handoff-Vorgabe) — anders als die geteilte
    /// `timeLabel`-Anzeige auf iOS („pos / dauer" in einem Text), s. `VLCPlayerControls`.
    func timeRow(time: PlaybackTime) -> some View {
        HStack {
            Text(PlaybackTime.formatted(time.position))
                .font(TextRole.meta.font.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PlayerChromePalette.textPrimary)
            Spacer()
            if let duration = time.duration {
                Text("−\(String(PlaybackTime.formatted(max(duration - time.position, 0))))")
                    .font(TextRole.meta.font.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(PlayerChromePalette.textSecondary)
            }
        }
        // B-582: Das Stufen-Abzeichen liegt als `overlay` über der Zeile, nicht darin — so
        // verändert es die Breite von Zeit und Restzeit nicht (B-575: eine fokusabhängige
        // Breitenänderung ließ den Scrubber-Punkt springen).
        .overlay(alignment: .center) {
            if let seekFeedback {
                seekStepBadge(seekFeedback)
            }
        }
        // Redundant zum Scrubber-`accessibilityValue` (VoiceOver liest sonst doppelt).
        .accessibilityHidden(true)
    }

    /// B-582: Zeigt die aktive Spulstufe („+30 Sek."). Die Information trägt der Text selbst,
    /// nicht die Farbe.
    func seekStepBadge(_ offset: TimeInterval) -> some View {
        // R9-4: heller Chip (helle Fläche, dunkle Schrift, `PlayerChromePalette.capsule…`), Meta 25 mit Tabellenziffern.
        Text("\(String(Self.seekStepValue(offset))) Sek.")
            .font(TextRole.meta.font.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(PlayerChromePalette.capsuleText)
            .padding(.horizontal, Spacing.s16)
            .padding(.vertical, Spacing.s8)
            .background(Capsule().fill(PlayerChromePalette.capsuleFill))
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: offset)
    }

    /// Vorzeichen und ganze Sekunden getrennt vom Lokalisierungsschlüssel aufbereitet, damit
    /// dieser mit genau einem Platzhalter auskommt („%@ Sek.").
    static func seekStepValue(_ offset: TimeInterval) -> String {
        let seconds = Int(abs(offset).rounded())
        return offset < 0 ? "−\(seconds)" : "+\(seconds)"
    }

    func scrubberAccessibilityValue(time: PlaybackTime) -> String {
        let base: String
        if isTimeShifted, let duration = time.duration {
            // B-891 PR 5: Sendungszeit in Worten, wie auf dem iPhone.
            base = ArchiveControlsState.spokenPlace(position: time.position, duration: duration)
        } else if let duration = time.duration {
            base = String(
                localized: "\(PlaybackTime.formatted(time.position)) von \(PlaybackTime.formatted(duration))"
            )
        } else {
            base = PlaybackTime.formatted(time.position)
        }
        // B-582: Die aktive Stufe gehört in den Wert, nicht nur ins Abzeichen — sonst bliebe sie
        // für VoiceOver unsichtbar.
        guard let seekFeedback else { return base }
        return base + String(localized: ", Sprung \(String(Self.seekStepValue(seekFeedback))) Sekunden")
    }
}
#endif
