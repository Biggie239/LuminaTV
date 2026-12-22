#if os(tvOS)
import IPTVDesignSystem
import IPTVEPG
import IPTVPlayerSession
import IPTVPlayback
import IPTVPresentation
import IPTVSync
import SwiftUI

/// tvOS-Panels aus B-533④ Task 4: „Audio & Untertitel" (Track-Panel) + „Info" — beide als
/// fokussierbare Glass-Fläche ÜBER dem weiterlaufenden Video. Für tvOS selbst gibt es keinen
/// pixelgenauen Handoff-Mock (nur das iPhone-Pendant „11b Audio & Untertitel", Glass-Sheet
/// rechts) — Geometrie/Glass-Stil hier folgen bewusst den bereits etablierten
/// `TVPlayerOverlay`-Konventionen (`iptvGlass`, Amber-Akzent, weiße Typo auf dunklem
/// Video-Hintergrund).
///
/// Beide Panels tragen ein EIGENES `.onExitCommand`, das NUR das jeweilige Panel schließt (ruft
/// `onClose()`, niemals `dismiss()`). SwiftUI dispatcht Exit-/Play-Pause-/Move-Commands an den
/// NÄCHSTEN Handler entlang der aktuell FOKUSSIERTEN Ansichtskette — exakt das Prinzip, das den
/// persistenten Root-`.onPlayPauseCommand` in `PlayerScreen` erst funktionieren lässt (s. dortige
/// B-529-Doku: „propagiert das Kommando auch bei fokussiertem Button", weil NICHTS Näheres es
/// abfängt). Solange der Fokus in einem Panel liegt, sieht der Root-`.onExitCommand { dismiss() }`
/// in `PlayerScreen` das Kommando nie — Zurück schließt deshalb strukturell IMMER zuerst nur das
/// Panel, nie direkt den Player. `PlayerScreen` bleibt in dieser Task unangetastet.
enum TVPlayerPanel: Hashable {
    case tracks
    case info
}

/// Gemeinsame Bühne beider Panels: abgedunkelter Vollbild-Scrim (rein optisch, nie am
/// Hit-Testing beteiligt) + zentrierter Inhalt.
/// Nicht `private`: `TVPlayerTrackPanel` wohnt seit dem Datei-Längen-Gate in einer eigenen
/// Datei und braucht dieselbe Bühne (SE-0169).
struct TVPlayerPanelBackdrop<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Info-Panel

/// „Info": reine Anzeige (Poster, Titel, Kategorie, Kurzbeschreibung aus `PlayerOverlayContext`) —
/// keine Engine-Interaktion. Der Chip ist nur sichtbar, wenn eine Beschreibung vorliegt (Gating in
/// `TVPlayerOverlay.chipsAndHintRow`); der Typ bleibt trotzdem robust, falls ihn künftig ein
/// weiterer Aufrufer ohne Beschreibung öffnet.
struct TVPlayerInfoPanel: View {
    let title: String
    let categoryLabel: String?
    let summary: String?
    let posterURL: String?
    /// B-890: Live-Beschreibung — Text in Leseblöcken (`ProgrammeDescriptionBlocks`) im höhenbegrenzten
    /// Scrollbereich; auf tvOS bewegt sich ein Scrollbereich nur, wenn der Fokus wandert (B-789).
    /// Film und Serie bleiben bei der bisherigen Anzeige.
    var readsInBlocks = false
    let onClose: () -> Void

    private enum FocusTarget: Hashable {
        case close
    }

    @FocusState private var focusedElement: FocusTarget?

    private static let posterSize = PlayerChromeMetrics.tvInfoPosterSize

    var body: some View {
        TVPlayerPanelBackdrop {
            HStack(alignment: .top, spacing: Spacing.s40) {
                posterView
                textColumn
            }
            .padding(PlayerChromeMetrics.tvPanelPadding)
            .frame(maxWidth: PlayerChromeMetrics.tvInfoPanelMaxWidth)
            .iptvGlass(.regular, in: .rect(cornerRadius: Radius.current.surface))
        }
        .onExitCommand(perform: onClose)
        .focusSection()
        // Reine Anzeige ohne Zeilen — der Schließen-Button ist zugleich das einzige und damit
        // garantiert vorhandene fokussierbare Element (nie null fokussierbare Elemente).
        .defaultFocus($focusedElement, .close)
        .onAppear { focusedElement = .close }
    }
}

private extension TVPlayerInfoPanel {
    @ViewBuilder
    var posterView: some View {
        if let posterURL, let url = URL(string: posterURL) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    posterPlaceholder
                }
            }
            .frame(width: Self.posterSize.width, height: Self.posterSize.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            .accessibilityHidden(true)
        }
    }

    var posterPlaceholder: some View {
        LinearGradient(
            colors: [.black, DesignTokens.elevatedBackground(for: .dark)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Titel in der Rolle „Reihentitel“, Kategorie Meta, Beschreibung Text 29 (R9-4). Farben nur primär und sekundär.
    var textColumn: some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    Text(title)
                        .font(TextRole.rowTitle.font)
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                    if let categoryLabel, !categoryLabel.isEmpty {
                        Text(categoryLabel)
                            .font(TextRole.meta.font)
                            .foregroundStyle(PlayerChromePalette.textSecondary)
                    }
                }
                Spacer(minLength: Spacing.s24)
                closeButton
            }
            if let summary, !summary.isEmpty {
                if readsInBlocks {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Spacing.s8) {
                            ForEach(Array(ProgrammeDescriptionBlocks.split(summary).enumerated()), id: \.offset) { _, block in
                                TVReadingBlock(colorScheme: .dark) {
                                    Text(verbatim: block)
                                        .font(TextRole.description.font)
                                        .foregroundStyle(PlayerChromePalette.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: PlayerChromeMetrics.tvInfoReadingMaxHeight)
                } else {
                    Text(summary)
                        .font(TextRole.description.font)
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if readsInBlocks {
                Text("Keine Beschreibung vorhanden")
                    .font(TextRole.description.font)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Schließen: rundes Glas im Maß der Kopfknöpfe (64), Symbol in Meta; der Fokusring folgt dem Kreis.
    var closeButton: some View {
        let diameter = TVPlayerOverlay.metrics.headerButtonDiameter
        return Button(action: onClose) {
            Image(systemName: "xmark")
                .font(TextRole.meta.font.weight(.semibold))
                .foregroundStyle(PlayerChromePalette.glyph)
                .frame(width: diameter, height: diameter)
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: diameter / 2))
        .iptvGlass(.clear, in: .circle)
        .focused($focusedElement, equals: .close)
        .accessibilityLabel(Text("Schließen"))
    }
}

// MARK: - VLCPlayerControls-Anbindung

/// Extension statt Änderung an `VLCPlayerControls` selbst — hält diese Datei unter der
/// SwiftLint-`file_length`-Warnschwelle (s. Doku dort an `openPanel`). Braucht deshalb Zugriff auf
/// mehrere zuvor `private` Members (`audioTracks`/`subtitleTracks`/`bump()`/`refreshTracks()`/
/// `togglePlayback()`/`seek(direction:)`), die dafür bewusst NICHT `private` sind (SE-0169: eine
/// `private extension` in einer ANDEREN Datei hätte sonst keinen Zugriff) — bleibt trotzdem
/// modulintern, keine öffentliche API-Fläche.
extension VLCPlayerControls {
    /// Zentraler Rückweg der Panels: schließt nur das Panel und startet danach die sichtbaren
    /// Player-Controls wieder in ihre reguläre Inaktivitätsphase.
    func closePanel() {
        openPanel = nil
        bump()
    }

    func tvOSOverlay(time: PlaybackTime?) -> some View {
        ZStack {
            TVPlayerOverlay(
                title: item.playerTitle,
                time: time,
                playbackState: playbackState,
                context: context,
                onSeek: seek(direction:),
                seekFeedback: shownSeekFeedback,
                onTogglePlayback: {
                    bump()
                    togglePlayback()
                },
                onRestart: {
                    bump()
                    clearSeekFeedback()
                    onPlayerUserSeek()
                    engine.seek(to: 0)
                },
                onOpenTrackPanel: {
                    bump()
                    refreshTracks()
                    openPanel = .tracks
                },
                onOpenInfoPanel: { bump(); openPanel = .info },
                showsInfoChip: showsInfoChip,
                videoGravity: gravity,
                onToggleFitFill: {
                    bump()
                    let next = gravity.fitFillToggled
                    gravity = next
                    engine.setVideoGravity(next)
                },
                onFocusInteraction: bump,
                isLive: item.kind == .live,
                liveEPGIcon: item.epgIconKey,
                canZap: canZap,
                // B-891 PR 5: ohne Gate `nil` — dann zeichnet das Overlay wie vorher.
                archive: overlayArchive,
                onStartFromBeginning: archiveActions.map { actions in
                    { bump(); clearSeekFeedback(); actions.startFromBeginning() }
                },
                onReturnToLive: archiveActions.map { actions in
                    { bump(); clearSeekFeedback(); actions.returnToLive() }
                },
                isPanelOpen: openPanel != nil,
                isShown: controlsVisible
            )
            // `disabled` nimmt eine Ansicht aus Hit-Testing UND tvOS-Fokuskette — solange ein Panel
            // offen ist, darf nichts vom 8b-Overlay mehr fokussierbar sein (sonst griffe Zurück am
            // Panel vorbei zum Root-`.onExitCommand`). Technik auf tvOS in PR #49 validiert (deren
            // `PlayerScreen`-Top-Bar ist seit Task 3 iOS-only) — dies ist ihr erster tvOS-Live-Einsatz.
            .disabled(openPanel != nil)
            // B-605: Die Abblendung im deaktivierten Zustand liegt bei den Chips in
            // `TVPlayerOverlay` (dort dokumentiert) — NICHT hier am Wurzelknoten, weil sie sonst
            // auch Titel, Zeitanzeige, Scrubber und die Abdunkelung erfasst und damit das Video
            // hinter einem offenen Panel heller macht. Genau das war mein erster Versuch.
            // Das Verhalten der Chips bleibt damit unverändert zum Stand vor B-605.

            liveInfoBanner
            // Das Zapp-Banner der versteckten Folge liegt bewusst NICHT hier: Dieser ganze Baum
            // wird bei versteckten Controls auf Deckkraft 0 gesetzt. Es hängt als Geschwister in
            // `PlayerPlaybackSurface`.
            panelOverlay
        }
    }

    /// B-890: Die laufende Live-Sendung samt Beschreibung (nur über den Zap-Controller — Live-Starts
    /// aus Favoriten/Suche tragen auf Apple TV heute keine Programmdaten).
    private var liveProgramme: ProgrammeInfo? {
        item.kind == .live ? zapController?.currentNowNext?.now : nil
    }

    /// Film und Serie wie bisher (`context?.summary`), Live bei vorhandener Beschreibung der
    /// laufenden Sendung. Der Chip folgt damit jedem Sendungswechsel.
    private var showsInfoChip: Bool {
        guard item.kind == .live else { return context?.summary != nil }
        // B-891: Zeitversetzt beschriebe das Panel die Live-Sendung, nicht die laufende Stelle
        // (wie auf dem iPhone: der Senderblock ist dann nicht antippbar).
        guard timeShiftedArchive == nil else { return false }
        return liveProgramme?.desc?.isEmpty == false
    }

    @ViewBuilder
    private var infoPanel: some View {
        if item.kind == .live {
            // Live: Sendungstitel, Sendername darunter, kein Poster (das Sender-Logo ist kein Plakat).
            TVPlayerInfoPanel(
                title: liveProgramme?.title ?? item.title,
                categoryLabel: zapController?.currentChannel?.name ?? item.title,
                summary: liveProgramme?.desc,
                posterURL: nil,
                readsInBlocks: true,
                onClose: closePanel
            )
        } else {
            TVPlayerInfoPanel(
                title: item.playerTitle,
                categoryLabel: context?.categoryLabel,
                summary: context?.summary,
                posterURL: context?.posterURL,
                onClose: closePanel
            )
        }
    }

    @ViewBuilder
    private var panelOverlay: some View {
        switch openPanel {
        case .tracks:
            TVPlayerTrackPanel(
                audioTracks: audioTracks,
                subtitleTracks: subtitleTracks,
                currentAudioSelection: engine.currentAudioSelection,
                currentSubtitleSelection: engine.currentSubtitleSelection,
                onSelectAudio: { track in
                    bump()
                    engine.setAudioTrack(track.id)
                },
                onSelectSubtitle: { track in
                    bump()
                    engine.setSubtitleTrack(track?.id)
                },
                currentRate: selectedPlaybackRate,
                // B-669: Bei Live gibt es die Spalte gar nicht — ein laufender Sender lässt sich
                // nicht schneller abspielen.
                onSelectRate: item.kind == .live ? nil : { choice in
                    bump()
                    engine.setPlaybackRate(choice)
                    selectedPlaybackRate = choice
                },
                onClose: closePanel
            )
        case .info:
            infoPanel
        case nil:
            EmptyView()
        }
    }
}

#if DEBUG
// MARK: - Prüfstand „von vorn" (B-891 PR 5, nur DEBUG, nur UI-Tests)

/// Startargument `-UITestArchivePlayer offered|expiring|timeShifted|failed`: Die App zeigt statt
/// ihrer Shell nur die echte Apple-TV-Bedienung (`VLCPlayerControls` mit `TVPlayerOverlay`) über
/// einer ungeladenen VLC-Engine — ohne Sitzung, ohne Quelle, ohne Netz. Die Nähte zur Sitzung
/// (`ArchiveControlActions`) sind erfundene Werte. Kein Produktionsschalter: Im Release-Build gibt
/// es weder Argument noch Code. Gelesen nur aus den Startargumenten, nie aus `UserDefaults`
/// (Muster `UITestStoreFixture`).
enum TVArchivePlayerFixture {
    enum Mode: String {
        /// Live mit Angebot „Von vorn".
        case offered
        /// Wie `offered`, aber die Sendung endet 20 s nach dem Start — der Chip verschwindet.
        case expiring
        case timeShifted
        /// Fehleransicht „lässt sich nicht von vorn abspielen" (F3).
        case failed
    }

    static let argument = "-UITestArchivePlayer"

    static func requestedMode(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return nil }
        return Mode(rawValue: arguments[index + 1])
    }
}

/// Der Prüfstand selbst. Übergänge bauen die Bedienung neu auf (`.id(attempt)`), wie es ein neuer
/// Wiedergabeversuch in der echten Sitzung tut (Plan K4a). Links/Rechts bei ausgeblendeter
/// Bedienung folgt `PlayerScreenContent.handleHiddenControlsSeek`.
struct TVArchivePlayerHarness: View {
    private enum Stage: Equatable {
        case live(offered: Bool)
        case timeShifted
        case failed
    }

    @State private var engine = VLCPlaybackEngine()
    @State private var stage: Stage
    @State private var attempt = 0
    @State private var offset: TimeInterval = 754
    @State private var controlsVisible = true
    @State private var gravity: VideoGravity = .fit
    @State private var isPaused = false
    @State private var revision = 0
    @State private var pendingSeekRequest: PlayerSeekRequest?
    @State private var seekRevision = 0
    private let programmeStart: Date
    private let programmeEnd: Date

    private static let item = PlayableItem(
        streamID: "uitest-archive", title: "Das Erste HD", kind: .live, archiveDays: 7
    )

    init(mode: TVArchivePlayerFixture.Mode, now: Date = Date()) {
        switch mode {
        case .offered:
            _stage = State(initialValue: .live(offered: true))
        case .expiring:
            _stage = State(initialValue: .live(offered: true))
        case .timeShifted:
            _stage = State(initialValue: .timeShifted)
        case .failed:
            _stage = State(initialValue: .failed)
        }
        if mode == .expiring {
            programmeStart = now.addingTimeInterval(-40 * 60)
            programmeEnd = now.addingTimeInterval(20)
        } else {
            programmeStart = now.addingTimeInterval(-25 * 60)
            programmeEnd = programmeStart.addingTimeInterval(45 * 60)
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if stage == .failed {
                PlayerPlaybackErrorView(
                    message: PlayerFailure.archiveUnavailable.localizedMessage,
                    onRetry: {}, onDismiss: {}, onReturnToLive: { transition(to: .live(offered: true)) }
                )
            } else {
                player
            }
        }
        .onPlayPauseCommand {
            reveal()
            isPaused.toggle()
        }
        .onMoveCommand { direction in
            guard stage == .timeShifted, !controlsVisible else { return }
            let seekDirection: SeekAccelerator.Direction
            switch direction {
            case .left: seekDirection = .backward
            case .right: seekDirection = .forward
            default: return
            }
            reveal()
            seekRevision += 1
            pendingSeekRequest = PlayerSeekRequest(direction: seekDirection, revision: seekRevision)
        }
    }

    private var player: some View {
        ZStack(alignment: .bottom) {
            // Bildattrappe unter der (leeren, durchsichtigen) Bildfläche: warme Fläche statt Schwarz,
            // damit die Abdunkelung sichtbar bleibt. Darüber läge sie vor der fokussierbaren Fläche.
            LinearGradient(
                // raster-ausnahme: Bildattrappe nur für den Prüfstand, kein Produktionsfarbwert
                colors: [Color(red: 0.42, green: 0.27, blue: 0.14), Color(red: 0.08, green: 0.12, blue: 0.2)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            VLCVideoSurface(engine: engine, isRemoteInputActive: !controlsVisible, onRemoteSelect: reveal)
                .takingRemoteFocus()
                .ignoresSafeArea()
            VLCPlayerControls(
                engine: engine, item: Self.item, playbackState: isPaused ? .paused : .playing,
                controlsVisible: $controlsVisible, gravity: $gravity, context: nil,
                zapController: nil, canZap: false, controlsInteractionRevision: revision,
                pendingSeekRequest: pendingSeekRequest, onTogglePlayback: { isPaused.toggle() },
                archiveControls: archiveControls, archiveActions: actions,
                onDismiss: {}, suppressLoadingAutoReveal: false,
                onSelectChannel: nil, onCancelChannelSelection: nil,
                allowsSurfaceZap: false, onSurfaceGesture: nil
            )
            .id(attempt)
            .opacity(controlsVisible ? 1 : 0)
            .accessibilityHidden(!controlsVisible)
            .allowsHitTesting(controlsVisible)
            .disabled(!controlsVisible)
        }
    }

    private var archiveControls: ArchiveControlsState? {
        let mode: ArchiveControlsState.Mode
        switch stage {
        case .live(offered: true): mode = .offered
        case .timeShifted: mode = .timeShifted
        case .live(offered: false), .failed: return nil
        }
        return ArchiveControlsState(
            mode: mode, programmeTitle: "Tagesschau extra",
            programmeStart: programmeStart, programmeEnd: programmeEnd
        )
    }

    private var actions: ArchiveControlActions {
        let duration = programmeEnd.timeIntervalSince(programmeStart)
        return ArchiveControlActions(
            position: { [offset] in .fixed(offset: offset, programmeDuration: duration) },
            startFromBeginning: {
                offset = 0
                transition(to: .timeShifted)
            },
            seek: { offset = $0 },
            // Wie die Sitzung: relativ zur angezeigten Stelle, geklemmt an Anfang und Live-Kante.
            // Die 700-ms-Sammelfrist der Sitzung bildet der Prüfstand nicht nach — die prüfen die
            // Paket-Tests (`PlayerSessionArchiveTests`).
            seekBy: { delta in
                guard let controls = archiveControls else { return }
                offset = controls.clampedOffset(offset + delta, now: Date())
            },
            returnToLive: { transition(to: .live(offered: true)) },
            refreshOffer: {}
        )
    }

    private func transition(to next: Stage) {
        stage = next
        attempt += 1
    }

    private func reveal() {
        controlsVisible = true
        revision += 1
    }
}
#endif
#endif
