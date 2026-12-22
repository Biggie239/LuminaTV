#if os(iOS)
import IPTVDesignSystem
import IPTVModels
import IPTVPlayback
import SwiftUI

/// Mittlerer Bedienblock des iPhone/iPad-Player-Overlays: Play/Pause und die beiden Sprungknöpfe.
///
/// Ausgelagert aus `PhonePlayerOverlay.swift` (Datei-Längen-Gate, Muster `TVHomeHeroStage+Header`
/// aus B-594) — der Ladezustand aus B-603 hat die Datei über die Grenze wachsen lassen. Reine
/// Verschiebung, kein Verhaltensunterschied; die genutzten Felder bleiben in `PhonePlayerOverlay`
/// und sind dafür nicht mehr `private` (SE-0169 begrenzt `private` auf die Deklarationsdatei).
extension PhonePlayerOverlay {
    /// 56 / 80 / 56 mit Abstand 48 (`PlayerChromeMetrics`); ±10 im Glas-Kreis wie Play (N4), alle drei in einem
    /// gemeinsamen `GlassEffectContainer`.
    @ViewBuilder
    var centerCluster: some View {
        GlassEffectContainer(spacing: chrome.centerSpacing) {
            // B-891: Zeitversetzt kommen die Sprungknöpfe zurück (±10 s über die Sitzung).
            HStack(spacing: chrome.centerSpacing) {
                if !isLive || isTimeShifted {
                    skipButton(systemImage: "gobackward.10", label: "10 Sekunden zurück", action: onSkipBackward)
                }
                playPauseButton
                if !isLive || isTimeShifted {
                    skipButton(systemImage: "goforward.10", label: "10 Sekunden vor", action: onSkipForward)
                }
            }
        }
    }

    /// B-603: Während Laden und Puffern steht hier eine Ladeanzeige statt des Play-Knopfes. Zuvor
    /// sah jeder Nicht-Laufzustand gleich aus, wodurch „lädt noch" von „hängt fest" nicht zu
    /// unterscheiden war — bei einem toten Sender wirkte es, als hätte man selbst pausiert.
    ///
    /// Im Ladezustand ist die Anzeige **kein Bedienelement**: Ein `Button` würde
    /// weiterhin `play()` auslösen und VoiceOver eine Aktion ankündigen, die nichts bewirkt — also
    /// genau der Mangel, den dieser Punkt behebt. Geometrie und Glas-Kreis bleiben identisch,
    /// damit die Mitte beim Zustandswechsel nicht springt (Rad im selben Kreis).
    @ViewBuilder
    var playPauseButton: some View {
        let diameter = chrome.centerPrimary
        if PlaybackControlDisplayState(playbackState) == .loading {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(PlayerChromePalette.glyph)
                .frame(width: diameter, height: diameter)
                .iptvGlassCircle(interactive: false)
                .accessibilityLabel(Text("Wird geladen…"))
        } else {
            Button(action: onTogglePlayback) {
                Image(systemName: playbackState == .playing ? "pause.fill" : "play.fill")
                    .font(PlayerGlyph.primary)
                    .dynamicTypeSize(PlayerGlyph.fixedTypeSize)
                    .frame(width: diameter, height: diameter)
            }
            .buttonStyle(.iptvGlass)
            .foregroundStyle(PlayerChromePalette.glyph)
            .iptvGlassCircle(interactive: true)
            .accessibilityLabel(Text(playPauseAccessibilityLabel))
            .designMeasured("player.play")
        }
    }

    // MARK: - Bedienungshilfe-Schrift (B-891, Nutzerentscheid)

    /// Ab AX1 wächst der untere Block so weit, dass er in die Bildmitte reicht und den mittleren
    /// Block überdeckte (Filme schon vor B-891). Dann sitzen Play und ±10 klein über der
    /// Zeitleiste, die Bildmitte bleibt frei. Gilt für Filme, Serien, zeitversetzt und Live.
    var usesInlineTransport: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    /// B-891 / B-1005: Bei Bedienungshilfe-Schrift rückt die Steuerung in die Zeile über der Zeitleiste;
    /// bei offenem Blatt tritt die mittige Steuerung ebenso zurück, damit sie auf schmaleren Fenstern
    /// (z. B. iPhone Duo im Tabletop-Hochformat) nicht halb vom Blatt überlagert wird.
    var hidesCenterCluster: Bool {
        usesInlineTransport || isAnySheetOpenForTransport
    }

    /// Dieselben Aktionen wie der mittlere Block, in 44-pt-Zielen. Live ohne Archiv: nur Play.
    var inlineTransportRow: some View {
        HStack(spacing: Spacing.s20) {
            if !isLive || isTimeShifted {
                inlineButton(systemImage: "gobackward.10", label: "10 Sekunden zurück", action: onSkipBackward)
            }
            if PlaybackControlDisplayState(playbackState) == .loading {
                ProgressView()
                    .tint(PlayerChromePalette.glyph)
                    .frame(width: chrome.controls.minTarget.width, height: chrome.controls.minTarget.height)
                    .accessibilityLabel(Text("Wird geladen…"))
            } else {
                inlineButton(
                    systemImage: playbackState == .playing ? "pause.fill" : "play.fill",
                    label: playPauseAccessibilityLabel, action: onTogglePlayback
                )
                .iptvGlassCircle(interactive: true)
            }
            if !isLive || isTimeShifted {
                inlineButton(systemImage: "goforward.10", label: "10 Sekunden vor", action: onSkipForward)
            }
        }
        .disabled(isAnySheetOpenForTransport)
        .designMeasured("player.inline")
    }

    /// Symbole bleiben fest (Steueranzeigen, kein Lesetext); die Zeile wächst so nicht mit.
    private func inlineButton(
        systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(PlayerGlyph.header)
                .dynamicTypeSize(PlayerGlyph.fixedTypeSize)
                .foregroundStyle(PlayerChromePalette.glyph)
                .frame(width: chrome.controls.minTarget.width, height: chrome.controls.minTarget.height)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    /// Nur für den bedienbaren Zweig — der Ladezustand trägt seine Ansage direkt an der Anzeige.
    var playPauseAccessibilityLabel: LocalizedStringKey {
        playbackState == .playing ? "Pause" : "Wiedergeben"
    }

    /// ±10 Sekunden im Glas-Kreis 56 wie Play (N4): über jedem Bild erkennbar. Der Kreis liegt über der
    /// 44-pt-Mindestgröße; `iptvGlassCircle` trägt auch die runde Trefferfläche.
    func skipButton(systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(PlayerGlyph.secondary)
                .dynamicTypeSize(PlayerGlyph.fixedTypeSize)
                .frame(width: chrome.centerSecondary, height: chrome.centerSecondary)
        }
        .buttonStyle(.iptvGlass)
        .foregroundStyle(PlayerChromePalette.glyph)
        .iptvGlassCircle(interactive: true)
        .accessibilityLabel(Text(label))
        .designMeasured(systemImage == "gobackward.10" ? "player.skipBack" : "player.skipForward")
    }
}
#endif
