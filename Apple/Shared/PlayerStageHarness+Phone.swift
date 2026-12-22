#if DEBUG && os(iOS)
import IPTVEPG
import IPTVModels
import IPTVPlayback
@testable import IPTVPlayerSession
import IPTVSync
import SwiftData
import SwiftUI

/// iPhone und iPad des Prüfstands (B-898 R9-1, nur DEBUG): die echte Bedienung `PhonePlayerOverlay` (reine Anzeige mit
/// Rückrufen) samt den Blättern „Wiedergabe“, „Sendungs-Info“ und „Sender“, mit erfundenen Werten. Das Senderblatt
/// läuft über einen **isolierten In-Memory-Speicher mit erfundenen Testsendern** und den echten Filter
/// (`PlayerStageChannelSheet`). Nicht erreichbar ist hier die Kapsel „Überspringen“ (braucht ein Ticket der Sitzung,
/// folgt mit R9-5).
extension PlayerStageHarness {
    @ViewBuilder
    var phoneContent: some View {
        backdrop
        PlayerStagePhoneOverlay(state: configuration.state)
    }
}

private struct PlayerStagePhoneOverlay: View {
    let state: PlayerStageFixture.State
    @State private var scrub: TimeInterval = 754

    private var now: Date { Date() }

    var body: some View {
        switch state {
        case .film:
            overlay(title: "Testfilm", category: "Film", isLive: false, time: vodTime, archive: nil)
        case .serie:
            overlay(title: PlayerStageHarness.episodeTitle, category: "Serie", isLive: false, time: vodTime, archive: nil)
        case .serieMarken:
            overlay(title: PlayerStageHarness.episodeTitle, category: "Serie", isLive: false, time: vodTime, archive: nil)
                .playerSegmentMarks(PlayerStageMarks.normal, isCovered: false)
        case .serieMarkenKurz:
            overlay(
                title: PlayerStageHarness.episodeTitle, category: "Serie", isLive: false,
                time: PlaybackTime(position: scrub, duration: 7_200), archive: nil
            )
            .playerSegmentMarks(PlayerStageMarks.short, isCovered: false)
        case .live:
            overlay(title: PlayerStageHarness.channelName, category: nil, isLive: true, time: nil, archive: nil)
        case .liveVonVorn:
            overlay(
                title: PlayerStageHarness.channelName, category: nil, isLive: true, time: nil,
                archive: archive(.offered)
            )
        case .zeitversetzt:
            overlay(
                title: PlayerStageHarness.channelName, category: nil, isLive: true,
                time: PlaybackTime(position: scrub, duration: 45 * 60), archive: archive(.timeShifted)
            )
        case .blattSpuren:
            overlay(title: "Testfilm", category: "Film", isLive: false, time: vodTime, archive: nil, trackSheetOpen: true)
            PhonePlayerTrackSheet(
                audioTracks: [MediaTrackChoice(id: "a1", name: "Deutsch"), MediaTrackChoice(id: "a2", name: "Englisch")],
                subtitleTracks: [MediaTrackChoice(id: "s1", name: "Deutsch")],
                currentAudioSelection: .track("a1"), currentSubtitleSelection: .off,
                onSelectAudio: { _ in }, onSelectSubtitle: { _ in },
                currentRate: .normal, onSelectRate: { _ in }, onClose: {}
            )
        case .blattInfo:
            overlay(
                title: PlayerStageHarness.channelName, category: nil, isLive: true, time: nil, archive: nil,
                infoOpen: true
            )
            PhoneProgrammeInfoSheet(
                channelName: PlayerStageHarness.channelName, logoURL: nil, epgIcon: nil,
                programme: ProgrammeInfo(
                    title: "Testsendung", start: now.addingTimeInterval(-25 * 60), stop: now.addingTimeInterval(20 * 60),
                    desc: "Erfundene Beschreibung für den Prüfstand. Sie hat mehrere Sätze, damit das Blatt Text zeigt."
                ),
                next: ProgrammeInfo(title: "Testfolge", start: now.addingTimeInterval(20 * 60), stop: now.addingTimeInterval(80 * 60)),
                onClose: {}
            )
        case .blattSender:
            overlay(
                title: PlayerStageHarness.channelName, category: nil, isLive: true, time: nil, archive: nil,
                channelListOpen: true
            )
            PlayerStageChannelSheet()
        default:
            EmptyView()
        }
    }

    private var vodTime: PlaybackTime { PlaybackTime(position: scrub, duration: scrub + 4646) }

    private func archive(_ mode: ArchiveControlsState.Mode) -> ArchiveControlsState {
        let start = now.addingTimeInterval(-25 * 60)
        return ArchiveControlsState(
            mode: mode, programmeTitle: "Testsendung", programmeStart: start, programmeEnd: start.addingTimeInterval(45 * 60)
        )
    }

    private func overlay(
        title: String, category: String?, isLive: Bool, time: PlaybackTime?, archive: ArchiveControlsState?,
        trackSheetOpen: Bool = false, infoOpen: Bool = false, channelListOpen: Bool = false
    ) -> PhonePlayerOverlay {
        PhonePlayerOverlay(
            title: title, categoryLabel: category, isLive: isLive, time: time,
            playbackState: .playing, gravity: .fit,
            isTrackSheetOpen: trackSheetOpen, isChannelListOpen: channelListOpen, isProgrammeInfoOpen: infoOpen,
            onOpenProgrammeInfo: nil, zapController: nil, liveEPGStore: nil, liveLookup: nil,
            liveLogoURLFallback: nil, liveEPGIconFallback: nil, posterURL: nil,
            onDismiss: {}, onTogglePlayback: {}, onSkipBackward: {}, onSkipForward: {}, onGravityCycle: {},
            scrubBinding: $scrub, onScrubEditingChanged: { _ in }, onScrubBeganAt: { _ in },
            onScrubMovedTo: { _ in }, onScrubDragEnded: {},
            onOpenTrackSheet: {}, onOpenChannelList: nil,
            archive: archive, onStartFromBeginning: {}, onReturnToLive: {}
        )
    }
}

/// Senderblatt des Prüfstands: das **echte** `PhoneChannelListSheet` über einem isolierten In-Memory-Speicher mit
/// erfundenen Testsendern (kein Netz, keine Quelle des Nutzers, keine Sitzung). Echt sind der Zap-Controller (mit
/// seinem Fenster um den „laufenden“ Sender), der Seitenlader und der Sichtbarkeitsfilter samt Promo-Platzhalter;
/// das Jugendschutz-Modell ist das echte, aber ohne Angebot im Build und ohne Laden (Sperrstand „aus“, nichts wird
/// gelesen oder geschrieben).
///
/// `@testable import IPTVPlayerSession` gilt nur in diesem DEBUG-Prüfstand: `loadInitialWindowIfNeeded()` ist paketintern
/// (genau diesen Aufruf macht die Sitzung selbst, `PlayerZapCoordinator.setUpZapControllerIfNeeded`). Sitzung,
/// Zap-Logik und Ladeweg bleiben unberührt.
private struct PlayerStageChannelSheet: View {
    /// Erfundene Sender; Position 6 ist ein Promo-Platzhalter und fällt im echten Filter heraus.
    private static let names: [String] = (1...30).map { index in
        index == 6 ? "#### Testwerbung ####" : "Teststation \(index)"
    }
    /// Roher Katalogindex des „laufenden“ Senders (Zeile „Teststation 9“).
    private static let currentIndex = 8

    @State private var model: Model?

    private struct Model {
        let container: ModelContainer
        let sourceID: UUID
        let zap: PlayerZapController
        let parental: ParentalControlModel
    }

    var body: some View {
        // `ZStack` statt `Group`: An einer leeren Gruppe (Modell noch nicht da) läuft `.task` nie an.
        ZStack {
            if let model {
                PhoneChannelListSheet(
                    sourceID: model.sourceID, groupTitle: "Alle", zapController: model.zap,
                    onSelect: { _ in true }, onClose: {}
                )
                .modelContainer(model.container)
                .environment(model.parental)
            }
        }
        .task { model = await Self.makeModel() }
    }

    private static func makeModel() async -> Model? {
        guard let container = try? ModelContainerFactory.makeInMemoryContainer() else { return nil }
        let sourceID = UUID()
        let seed = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Prüfstand")
        source.id = sourceID
        seed.insert(source)
        guard (try? seed.save()) != nil else { return nil }
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let channels = names.enumerated().map { index, name in
            CachedChannelDTO(streamID: "stage-\(index)", name: name, groupTitle: "Alle", kind: .live)
        }
        guard (try? await repository.replaceChannels(sourceID: sourceID, channels)) != nil else { return nil }
        let zap = PlayerZapController(
            context: LiveZapContext(
                sourceID: sourceID, groupTitle: "Alle", startIndex: currentIndex, totalCount: names.count, order: .playlist
            ),
            modelContainer: container
        )
        await zap.loadInitialWindowIfNeeded()
        let parental = ParentalControlModel(
            store: KeychainParentalControlStore(), authenticator: LocalDeviceOwnerAuthenticator(), isOffered: false
        )
        return Model(container: container, sourceID: sourceID, zap: zap, parental: parental)
    }
}
#endif
