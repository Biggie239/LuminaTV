#if DEBUG
import IPTVDesignSystem
import IPTVModels
import IPTVPlayerSession
import IPTVSync
import SwiftUI

/// Der Prüfstand selbst (B-898 R9-1, nur DEBUG): zeigt je Startargument (`PlayerStageFixture`) eine Player-Fläche mit
/// erfundenen Werten über einem wählbaren Testbild. Er hängt an keiner Sitzung, Engine, Quelle und keinem Netz; die
/// Ansichten sind die **echten** Ansichten des Players (Wiedergabe-Ebene und Engines fehlen, das Testbild ersetzt das Video).
///
/// **Dunkel einmal an der Wurzel**, wie in `PlayerScreenContent` (`.environment(\.colorScheme, .dark)`): Der App-Modus
/// (`-UITestPlayerAppMode`) liegt außen, die Player-Flächen sehen immer dunkel.
struct PlayerStageHarness: View {
    let configuration: PlayerStageFixture.Configuration

    /// Erfundene Werte — nie echte Titel.
    static let channelName = "Teststation Eins"
    static let episodeTitle = "Testserie · S1 · E4"

    init(configuration: PlayerStageFixture.Configuration) {
        self.configuration = configuration
        // Radio-Testlogos: erzeugte Bilder statt Netz (nur dieser Prüfstand, siehe `PlayerStageRadioLogos`).
        PlayerStageRadioLogos.install()
    }

    var body: some View {
        content
            // Wie `AppRootView`: der App-Tint liegt außerhalb des Players und löst dort, wo er gezeichnet wird, auf.
            .tint(DesignTokens.adaptiveAccent)
            .preferredColorScheme(configuration.appMode?.colorScheme)
    }

    @ViewBuilder
    private var content: some View {
        if let dialog = PlayerStageDialogProbe.Kind(configuration.state) {
            PlayerStageDialogProbe(kind: dialog)
        } else if configuration.state.isTVOnly {
            #if os(tvOS)
            stage { tvContent }
            #else
            Text(verbatim: "Zustand nur auf Apple TV")
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            #endif
        } else if configuration.state.isPhoneOnly {
            #if os(iOS)
            stage { phoneContent }
            #else
            Text(verbatim: "Zustand nur auf iPhone und iPad")
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            #endif
        } else {
            stage { sharedContent }
        }
    }

    /// Wurzel wie im Player: schwarzer Grund, darüber die Fläche, dunkles Farbschema für alles.
    private func stage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content()
        }
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        // Wie `PlayerScreen`: Der Player erlaubt auf dem iPhone das Querformat; ohne das bliebe der Prüfstand hochkant.
        .onAppear { AppOrientationLock.beginPlayerPresentation() }
        .onDisappear { AppOrientationLock.endPlayerPresentation() }
        #endif
    }

    // MARK: - Testbild

    /// Das Testbild unter durchsichtigen Flächen: weiß (schlechtester Fall der Leseregel), schwarz oder Verlauf.
    @ViewBuilder
    var backdrop: some View {
        switch configuration.backdrop {
        case .white: Color.white.ignoresSafeArea()
        case .black: Color.black.ignoresSafeArea()
        case .gradient:
            LinearGradient(colors: [.white, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
    }

    // MARK: - Flächen auf beiden Plattformen

    @ViewBuilder
    private var sharedContent: some View {
        switch configuration.state {
        case .laden:
            ProgressView().tint(.white)
            PlayerTopBar(title: Self.channelName, onDismiss: {})
        case .fehler:
            PlayerPlaybackErrorView(
                message: PlayerFailure.liveStreamUnavailable.localizedMessage, onRetry: {}, onDismiss: {}
            )
        case .fehlerFassung:
            PlayerPlaybackErrorView(
                message: PlayerFailure.liveStreamUnavailable.localizedMessage, onRetry: {}, onDismiss: {}, onChooseOtherVersion: {}
            )
        case .fehlerVonVorn:
            PlayerPlaybackErrorView(
                message: PlayerFailure.archiveUnavailable.localizedMessage, onRetry: {}, onDismiss: {}, onReturnToLive: {}
            )
        case .wartekarte:
            ProviderWaitLayer(
                wait: PlayerSessionModel.ProviderWait(round: 2, nextRetryAt: Date().addingTimeInterval(3600)),
                onCancel: {},
                topBar: { PlayerTopBar(title: Self.channelName, onDismiss: {}) }
            )
        case .verdraengt:
            // Phase `.displaced`: schwarze Fläche mit Titelzeile (der Dialog darüber ist `dialogVerdraengt`).
            PlayerTopBar(title: Self.channelName, onDismiss: {})
        case .countdown:
            backdrop
            AutoplayCountdownOverlay(
                entry: EpisodeAutoplayQueue.Entry(
                    item: PlayableItem(streamID: "stage-next", title: Self.episodeTitle, kind: .series),
                    seasonNumber: 1, episodeNumber: 5, displayLabel: "S1 · E5 · Testfolge"
                ),
                onPlayNow: {}, onCancel: {}
            )
        case .kapselUeberspringen:
            backdrop
            PlayerStageCapsule(kind: .skip)
        case .kapselNaechsteFolge:
            backdrop
            PlayerStageCapsule(kind: .nextEpisode)
        case .kapselZaehlung:
            backdrop
            PlayerStageCapsule(kind: .countdown(focus: .primary))
        case .kapselZaehlungAbbrechen:
            backdrop
            PlayerStageCapsule(kind: .countdown(focus: .cancel))
        case .radio:
            RadioPlaybackSurface(title: "Teststation Radio", logoURL: nil)
        case .radioLogoDunkel:
            RadioPlaybackSurface(title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.dunkel))
        case .radioLogoHell:
            RadioPlaybackSurface(title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.hell))
        case .radioLogoBunt:
            RadioPlaybackSurface(title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.bunt))
        default:
            EmptyView()
        }
    }
}
#endif
