#if DEBUG && os(tvOS)
import IPTVDesignSystem
import IPTVEPG
import IPTVPlayback
import IPTVPlayerSession
import SwiftUI

/// Apple TV des Prüfstands (B-898 R9-4, nur DEBUG): die **echte** Bedienung `TVPlayerOverlay`, die Live-Zeile bzw. Banner-Karte
/// (`PlayerZapBanner`) und die Panels „Wiedergabe“ und „Info“, mit erfundenen Werten über dem Testbild
/// (`-UITestPlayerImage white|black|gradient`). Ohne Engine, Sitzung, Quelle, Netz und Jugendschutz; die Rückrufe sind leer.
///
/// Damit sind der Fokusring am Spulknopf und an der Spur über hellem und dunklem Bild belegbar, auch der Fall „Dauer
/// unbekannt“ (`tvFilmOhneDauer`), der mit echter Wiedergabe nicht erreichbar ist (Film und Prüfstand „Archiv“ kennen die
/// Dauer sofort). Nicht Teil dieses Prüfstands: `TVArchivePlayerHarness` (echte Bedienung über der VLC-Engine, unverändert).
extension PlayerStageHarness {
    @ViewBuilder
    var tvContent: some View {
        backdrop
        PlayerStageTVContent(state: configuration.state)
    }
}

private struct PlayerStageTVContent: View {
    let state: PlayerStageFixture.State

    private let now = Date()

    var body: some View {
        switch state {
        case .tvFilm:
            overlay(time: PlaybackTime(position: 754, duration: 5_400), isLive: false, seekFeedback: 30)
        case .tvFilmOhneDauer:
            // R9-7 (Fassung 2 F8): absichtlich mit nicht leeren Marken in der Umgebung — ohne bekannte Dauer darf keine Markierung stehen.
            overlay(time: PlaybackTime(position: 754, duration: nil), isLive: false, seekFeedback: nil)
                .playerSegmentMarks(PlayerStageMarks.normal, isCovered: false)
        case .tvSerieMarken:
            overlay(time: PlaybackTime(position: 754, duration: 5_400), isLive: false, seekFeedback: nil)
                .playerSegmentMarks(PlayerStageMarks.normal, isCovered: false)
        case .tvSerieMarkenKurz:
            overlay(time: PlaybackTime(position: 754, duration: 7_200), isLive: false, seekFeedback: nil)
                .playerSegmentMarks(PlayerStageMarks.short, isCovered: false)
        case .tvLive:
            overlay(time: nil, isLive: true, seekFeedback: nil)
            banner(embedded: true)
        case .tvZapKarte:
            banner(embedded: false)
        case .tvRadio:
            RadioPlaybackSurface(title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.dunkel))
            overlay(time: nil, isLive: true, seekFeedback: nil)
            banner(embedded: true)
        case .tvBlattSpuren:
            overlay(time: PlaybackTime(position: 754, duration: 5_400), isLive: false, seekFeedback: nil)
                .disabled(true)
            TVPlayerTrackPanel(
                audioTracks: [MediaTrackChoice(id: "a1", name: "Deutsch"), MediaTrackChoice(id: "a2", name: "Englisch")],
                subtitleTracks: [MediaTrackChoice(id: "s1", name: "Deutsch")],
                currentAudioSelection: .track("a1"), currentSubtitleSelection: .off,
                onSelectAudio: { _ in }, onSelectSubtitle: { _ in },
                currentRate: .normal, onSelectRate: { _ in }, onClose: {}
            )
        case .tvBlattInfo:
            overlay(time: PlaybackTime(position: 754, duration: 5_400), isLive: false, seekFeedback: nil)
                .disabled(true)
            TVPlayerInfoPanel(
                title: PlayerStageHarness.episodeTitle, categoryLabel: "Serie",
                summary: "Erfundene Beschreibung für den Prüfstand. Sie hat mehrere Sätze, damit das Panel Text zeigt.",
                posterURL: Self.posterURL, onClose: {}
            )
        default:
            EmptyView()
        }
    }

    /// Ungültiges Schema: Der Ladeweg scheitert sofort, das Plakat zeigt den Platzhalter (kein Netz im Prüfstand).
    private static let posterURL = "stage://plakat"

    private func overlay(time: PlaybackTime?, isLive: Bool, seekFeedback: TimeInterval?) -> TVPlayerOverlay {
        TVPlayerOverlay(
            title: isLive ? PlayerStageHarness.channelName : PlayerStageHarness.episodeTitle,
            time: time, playbackState: .paused,
            context: isLive ? nil : PlayerOverlayContext(
                posterURL: Self.posterURL, categoryLabel: "Serie",
                summary: "Erfundene Beschreibung für den Prüfstand."
            ),
            onSeek: { _ in }, seekFeedback: seekFeedback, onTogglePlayback: {}, onRestart: {},
            onOpenTrackPanel: {}, onOpenInfoPanel: {}, showsInfoChip: true, videoGravity: .fit,
            onToggleFitFill: {}, onFocusInteraction: {}, isLive: isLive, liveEPGIcon: nil, canZap: isLive
        )
    }

    private func banner(embedded: Bool) -> some View {
        PlayerZapBanner(
            channelName: PlayerStageHarness.channelName, logoURL: nil, epgIcon: nil,
            position: (index: 2, total: 6),
            previousChannelName: "Teststation Null", nextChannelName: "Teststation Zwei",
            nowNext: NowNext(
                now: ProgrammeInfo(
                    title: "Testsendung", start: now.addingTimeInterval(-25 * 60), stop: now.addingTimeInterval(20 * 60)
                ),
                next: ProgrammeInfo(title: "Danach", start: now.addingTimeInterval(20 * 60), stop: now.addingTimeInterval(60 * 60))
            ),
            isEmbeddedInControls: embedded, showsNavigationHints: !embedded
        )
        .allowsHitTesting(false)
    }
}
#endif
