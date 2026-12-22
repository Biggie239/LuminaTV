import AVKit
import Foundation
import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVPlayback
import IPTVSync
import IPTVDownloads
import IPTVMetadata
import IPTVPlayerSession

/// Schlüssel des gerätelokalen Autoplay-Schalters (B-604).
enum AutoplayNextEpisodeSetting {
    static let key = "autoplayNextEpisode"
}

/// Vollbild-Player für Live-, VOD- und Serien-Wiedergabe. Löst die URL zur Laufzeit auf und
/// routet einen sendbaren `PlayableItem`-Snapshot an die passende Engine (ADR 0002).
struct PlayerScreenContent: View {
    let session: PlayerSessionModel
    /// Der AVKit-Controller, mit dem dieser Player aus Bild-in-Bild zurückkehrt. AVKit ist eine
    /// App-Angelegenheit, deshalb liegt er hier und nicht in der `RestoreSession` des Pakets.
    private let resumeController: AVPlayerViewController?
    /// B-876 PR 6: Das Tor (`PlayerScreen`) verdeckt den Player, solange nach einer neuen Sperre
    /// (Hintergrund) noch geprüft wird, ob der Titel gesperrt ist. Dann pausiert die Wiedergabe;
    /// bei einem erlaubten Titel läuft sie danach unverändert weiter (kein Neuaufbau).
    let isCovered: Bool
    /// B-908 P4b: Der Erststart liest den Stand des Titels (nur von der Filmseite mit Fassungswahl, sonst `false`).
    let titleResume: Bool
    let titleEpisodeDirectory: TitleEpisodeDirectoryContext?
    /// B-907 PR 5b: Der Serienkontext der Detailseite (IMDb-Nummer der Serie) für die Abschnittsmarken. `nil` heißt
    /// Start ohne Kontext: nur gespeicherte Marken, nie Netz. `PlayerScreen` reicht ihn nur bei einem frischen Start
    /// durch (nie bei der Rückkehr aus Bild-in-Bild).
    let segmentContext: SeriesSegmentContext?
    /// B-908 P4e-1: meldet den Wiedergabebeginn (`PlayerSessionModel.playbackBeganGeneration`) mit dem Inhalt, dessen
    /// Start begann; nur unabgedeckt. Vorgabe `nil`: kein neuer Weg.
    let onPlaybackBegan: ((PlayableItem) -> Void)?
    /// B-908 P4e-2: das Angebot „Andere Fassung wählen“ für die Fehleransicht (Vorgabe `nil`: keine Änderung).
    let versionOffer: PlayerBoundOffer?

    /// **Nur für den ERSTEN Aufbau nach einem Restore**.
    ///
    /// `AVPlayerViewControllerRepresentable.makeUIViewController` weist bei gesetztem
    /// `existingController` bewusst keinen neuen Player zu — es verlässt sich darauf, dass der
    /// übergebene Controller bereits die passende Engine trägt. Diese Zusage gilt genau so lange,
    /// wie der Restore läuft: `advanceToNextEpisode` und `retryPlayback` bauen eine NEUE Engine
    /// und räumen dabei `activeResumeSession` ab. Ein eingefrorener Controller würde dann mit
    /// einer bereits geleerten Wiedergabe weiterverwendet — Ton ohne Bild. Vor dem Umzug ins Paket
    /// las diese Stelle `session.activeResumeSession?.controller` und war aus demselben Grund
    /// dynamisch; das ist hier wiederhergestellt.
    private var restoredControllerForCurrentAttempt: AVPlayerViewController? {
        session.activeResumeSession == nil ? nil : resumeController
    }

    /// Die Sitzung gehört dem Wrapper (`PlayerScreen`): Er braucht die laufende Wiedergabeidentität
    /// für das Tor der harten Grenze (B-876).
    init(
        session: PlayerSessionModel, resumeController: AVPlayerViewController?, isCovered: Bool, titleResume: Bool = false,
        titleEpisodeDirectory: TitleEpisodeDirectoryContext? = nil,
        segmentContext: SeriesSegmentContext? = nil, onPlaybackBegan: ((PlayableItem) -> Void)? = nil,
        versionOffer: PlayerBoundOffer? = nil
    ) {
        self.session = session
        self.resumeController = resumeController
        self.isCovered = isCovered
        self.titleResume = titleResume
        self.titleEpisodeDirectory = titleEpisodeDirectory
        self.segmentContext = segmentContext
        self.onPlaybackBegan = onPlaybackBegan
        self.versionOffer = versionOffer
    }

    @Environment(ParentalControlModel.self) var parentalControl
    @Environment(\.dismiss) var dismiss
    @Environment(\.downloadUIController) var downloadUIController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(PiPPlaybackHolder.self) var pipHolder
    @Environment(AppPlaybackEngineFactory.self) var engineFactory
    /// B-907 PR 5b: die eine Abschnitts-Anbindung der App (`nil` im Testmodus). Gelesen nur in `playerDependencies`
    /// (`PlayerScreen+Gate`).
    @Environment(\.episodeSegmentService) var episodeSegmentService
    /// Sichtbarkeit der eigenen VLC-Bedienebene inklusive Top-Bar.
    /// Nicht `private`: die Ebene des Überspringen-Knopfs (`PlayerScreen+SkipOffer.swift`) liest sie (B-907).
    @State var controlsVisible = true
    /// B-718: gerätelokal, ab Werk an. Sperrt Wisch, VoiceOver und tvOS-Links/Rechts — nicht die Senderliste.
    @AppStorage(LiveZapSetting.key) private var allowsLiveZap = true
    /// B-529: hochgezählt bei jedem Root-Play/Pause — setzt in `VLCPlayerControls`
    /// den Auto-Hide-Timer synchron zurück (verhindert das Ausblenden im Pausenzustand durch die
    /// asynchrone `.paused`-Meldung von VLC).
    @State private var controlsInteractionRevision = 0
    /// Von `AVPlayerViewControllerRepresentable` gemeldet (nur AVKit-Pfad, ADR 0003) — steuert in
    /// `handleDisappear`, ob die Engine an `pipHolder` übergeben statt abgerissen wird. Nicht mehr
    /// `private` (SE-0169, B-604-Schnitt): der Abbau-Pfad liegt jetzt in `PlayerScreen+Content.swift`.
    @State private var isPiPActive = false
    /// B-582: Spul-Anforderung der Wurzel an die Controls bei ausgeblendeten Controls. Unbedingt
    /// deklariert wie `context`/`zapController` — Swift erlaubt keine Bedingung in Argumentlisten.
    @State private var pendingSeekRequest: PlayerSeekRequest?
    @State private var seekRequestRevision = 0
    /// B-907: Fokusziel in der Kapsel „Überspringen“/„Nächste Folge“ (unbedingt deklariert).
    @FocusState var skipOfferFocus: SkipOfferFocusTarget?
    /// B-907: Liegt eine Player-Fläche über dem Video? Aus der Meldung der Bedienung (`PlayerControlsMetricsKey`)
    /// gespiegelt, damit Zeichnen, Zählung, Ansage, Fokus-Tor und Kommando-Politik **einen** Wert lesen.
    @State var skipOfferSurfaceCovers = false
    /// B-604: Schalter „Nächste Folge automatisch abspielen", Standard AN (Produktentscheid).
    /// Gerätelokal wie alle Verhaltens-Schalter (Muster `LiveZapSetting`).
    @AppStorage(AutoplayNextEpisodeSetting.key) private var isAutoplayEnabled = true
    #if DEBUG
    /// B-908 P5e: Beobachtet den Debug-Öffner des Lese-Tors, damit ein Torwechsel auch bei
    /// pausiertem Film Kapsel, VoiceOver und AVKit-Systemaktion sofort neu berechnet und abräumt.
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif

    var body: some View {
        ZStack {
            // B-505: Wisch auf der schwarzen Grundfläche schließt auch Lade- und Fehlerphase —
            // ein hängender Provider sperrt niemanden ein. Während der Wiedergabe liegt die
            // Engine-Fläche darüber und bringt ihre eigene Wisch-Erkennung mit.
            Color.black
                .ignoresSafeArea()
                .playerSwipeDownToDismiss { dismiss() }

            switch session.phase {
            case .resolving:
                resolvingContent
            case .playing:
                if let engine = session.engine {
                    PlayerPlaybackSurface(
                        engine: engine,
                        item: session.currentItem,
                        source: session.source,
                        autoplayQueue: session.autoplayQueue,
                        downloadLease: session.activePlaybackLease,
                        holder: pipHolder,
                        existingController: restoredControllerForCurrentAttempt,
                        playbackState: session.playbackState,
                        context: session.overlayContext,
                        zapController: session.zap.controller,
                        canZap: session.zap.canZap,
                        controlsInteractionRevision: controlsInteractionRevision,
                        videoSurfaceYieldsFocus: skipOfferYieldsVideoFocus, systemSkipOffer: systemSkipOffer,
                        pendingSeekRequest: pendingSeekRequest,
                        controlsVisible: $controlsVisible,
                        isPiPActive: $isPiPActive,
                        onPiPChange: { session.notePiPActive($0) },
                        videoGravity: Binding(
                            get: { session.videoGravity },
                            set: { session.setVideoGravity($0) }
                        ),
                        onFitFillToggle: toggleFitFillGravity,
                        onTogglePlayback: session.togglePlayback,
                        // B-891 PR 4: ohne Gate keine Nähte — die Bedienung bleibt wie vorher.
                        archiveControls: session.archiveControlsState,
                        archiveActions: session.offersArchivePlayback ? session.archiveControlActions : nil,
                        onShowControls: {
                            #if os(tvOS)
                            revealControls()
                            #endif
                        },
                        onRetry: retryTapped,
                        onDismiss: { dismiss() },
                        onSwipeDismiss: { dismiss() },
                        // `isZapCommandAllowed`, nicht die Fernbedienungs-Regel: An diesem
                        // Aufruf hängen auf der Fläche darunter auch die VoiceOver-Aktionen,
                        // und die dürfen auf der Apple TV nicht mit den sichtbaren Knöpfen
                        // verschwinden.
                        // B-891 F4: Zeitversetzt zappt der Wisch nicht; die Senderliste bleibt.
                        onZap: session.archivePlayback == nil && session.zap.isZapCommandAllowed(
                            settingEnabled: allowsLiveZap,
                            controlsVisible: controlsVisible
                        )
                            ? { direction in
                                let mapped: LiveZapWindow<CachedChannelSnapshot>.Direction =
                                    direction == .next ? .next : .previous
                                session.zap.requestZapNeighbor(
                                    mapped,
                                    settingEnabled: allowsLiveZap,
                                    controlsVisible: controlsVisible
                                )
                            }
                            : nil,
                        suppressLoadingAutoReveal: {
                            #if os(tvOS)
                            session.zap.tvControlMode.isActive && !controlsVisible
                            #else
                            false
                            #endif
                        }(),
                        showsTransientZapBanner: {
                            #if os(tvOS)
                            session.zap.showsTransientBanner
                            #else
                            false
                            #endif
                        }(),
                        onSelectChannel: { rawIndex in
                            await session.zap.requestAbsoluteZap(
                                rawIndex: rawIndex,
                                controlsVisible: controlsVisible
                            )
                        },
                        onCancelChannelSelection: session.zap.cancelAbsoluteZapSelection
                    )
                    // B-604: Während des Countdowns ist das Overlay das gesamte
                    // Interface — die Wiedergabefläche muss aus der Fokuskette. Auf tvOS besitzt der
                    // eingebettete `AVPlayerViewController` den Fokus bereits; ohne dieses
                    // `.disabled` liefe `.defaultFocus` des Overlays ins Leere und die Fernbedienung
                    // bediente unsichtbare Systemcontrols — „Jetzt abspielen" und „Abbrechen" wären
                    // unerreichbar. Muster wie beim Import-Overlay, das den darunterliegenden
                    // `TabView` aus demselben Grund deaktiviert. Bewusst OHNE `#if`: Auch auf iOS
                    // sind Taps auf halb verdeckte Controls während des Countdowns nur Störung.
                    // Die schwarze Grundfläche mit `playerSwipeDownToDismiss` liegt darunter und
                    // bleibt unberührt — der Ausweg per Wisch bleibt also erhalten.
                    .disabled(session.autoplayPrompt != nil).playerSegmentMarks(session.episodeSegmentMarks, isCovered: isCovered)
                    // Zap-Affordances nur für VLC (Produktentscheid
                    // „Zappen v1 nur VLC+Gruppenlisten", AVKit-Pfad unangetastet) — derselbe späteste
                    // sichere Punkt wie das `!(engine is AVKitPlaybackEngine)`-Gate weiter unten.
                    .task {
                        await session.zap.setUpZapControllerIfNeeded(isVLC: !(engine is AVKitPlaybackEngine))
                    }
                }
            case .failed(let failure):
                failedContent(failure)
            case .waitingForProvider(let wait):
                waitingContent(wait, onCancel: session.cancelProviderWait)
            case .displaced:
                // B-860 PR 2c: schwarze Fläche mit Titelzeile; der Dialog darüber (siehe unten) fragt.
                playerTopBar
            }

            // B-604: Countdown zur nächsten Folge — oberste Ebene, damit er für beide Engines und
            // beide Plattformen an EINER Stelle liegt (`PlayerScreen+Autoplay.swift`).
            autoplayCountdownLayer
        }
        // B-907: Knopf „Überspringen“/„Nächste Folge“ als Geschwister-Ebene; er sitzt über dem gemessenen
        // unteren Bedienblock (`PlayerControlsMetrics`), nie über festen Zahlen.
        .overlayPreferenceValue(PlayerControlsMetricsKey.self) { skipOfferLayer(metrics: $0) }
        .onPreferenceChange(PlayerControlsMetricsKey.self) { skipOfferSurfaceCovers = $0.coversVideo }
        .onChange(of: parentalControl.revision) { _, _ in session.revalidateTitleResumeOffer() }
        .onChange(of: parentalControl.catalogEpoch) { _, _ in session.revalidateTitleResumeOffer() }
        .onChange(of: isPiPActive) { _, active in session.notePiPActive(active) }
        .modifier(TitleResumeGateObserver { session.revalidateTitleResumeOffer() })
        .environment(\.onPlayerUserSeek, { session.noteUserSeek() })
        // B-898 R9-1: Das dunkle Farbschema gilt genau hier, einmal für alle eigenen Ebenen (Phasen, Countdown,
        // Überspringen-Ebene). Der Platz ist Absicht: hinter dem Überspringen-Overlay, aber VOR den drei
        // Dialog-Trägern (`.background { … .alert … }`) und dem Dialog „Lokales Netzwerk“ unten. Die liegen
        // außerhalb dieser Umgebung, die System-Dialoge behalten also ihre heutige Tönung und folgen dem App-Modus.
        // R9-6 (N9): dieselbe Zeile trägt die zwei Haptik-Ticks (nur lesend, `PlayerHaptics.swift`); eine eigene Zeile sprengte die Längengrenze.
        .environment(\.colorScheme, .dark).playerHaptics(hapticInput(isPiPActive: isPiPActive))
        .onAppear {
            // **Anhängen und Anmelden gehören in denselben Haken**.
            // Lag `attach` im `.task`, gab es ein Fenster, in dem die Präsenz schon
            // angemeldet war, das Sitzungsmodell seine Abhängigkeiten aber noch nicht kannte —
            // ein Abbau in genau diesem Fenster hätte den Player nie wieder abgemeldet und die
            // automatische Aktualisierung dauerhaft blockiert. `attach` ist idempotent, eine
            // erneute Präsentation kostet also nichts.
            session.attach(playerDependencies)
            // B-777/B-876: Die Anmeldung beim `PlayerPresenceTracker` liegt im Sitzungsmodell
            // (`PlayerPresencePort`, Besitzmarke) — ein Restore zählt seit dem Detach schon.
            session.handleAppear()
            #if os(iOS)
            AppOrientationLock.beginPlayerPresentation()
            #endif
        }
        // B-891 PR 4/5: Der Wechsel zwischen Live und zeitversetzt baut die Bedienung neu auf —
        // VoiceOver sagt ihn deshalb hier an, wo der Zustand den Neuaufbau überlebt. Angesagt wird
        // nur ein von der Sitzung bestätigter Wechsel (erstes Bild), nie ein Fehler.
        // Gilt seit PR 5 auch auf dem Apple TV; ohne Gate entsteht nie eine Ansage.
        .onChange(of: session.archiveAnnouncement) { _, announcement in
            guard let announcement else { return }
            AccessibilityNotification.Announcement(
                announcement.kind == .timeShifted
                    ? String(localized: "Zeitversetzt: Die Sendung läuft von vorn.")
                    : String(localized: "Zurück bei Live.")
            ).post()
        }
        .task(id: session.resolveAttempt) {
            // Bleibt hier: Die Szenenlage gilt je Ladeversuch neu — eine frisch gebaute Engine
            // muss erfahren, dass die App im Hintergrund steht (B-420).
            session.scenePhaseChanged(scenePhase.playerSceneActivity)
            await session.resolveAndLoad(isAutoplayEnabled: isAutoplayEnabled)
        }
        // Der Dialog liegt auf dem schwarzen Player; seine Knopfflächen sind deshalb dunkelgrau.
        // Das helle App-Amber (#a04e00) erreicht darauf nur etwa 1,5:1, das Dunkel-Amber etwa 5:1.
        // Der Träger begrenzt die Tönung auf den Dialog, die Player-Bedienung bleibt unberührt.
        .background {
            Color.clear
            .alert(
                "Download läuft",
                isPresented: Binding(
                    get: { session.pauseDownloadRequest != nil },
                    // Die Knöpfe antworten selbst; ein System-Schließen ohne Antwort gibt es bei einem
                    // Alert nicht.
                    set: { _ in }
                ),
                presenting: session.pauseDownloadRequest
            ) { request in
                Button(request.resumable ? "Download pausieren und abspielen" : "Abspielen, Download neu starten") {
                    session.answerPauseDownloadRequest(confirmed: true)
                }
                Button("Abbrechen", role: .cancel) {
                    session.answerPauseDownloadRequest(confirmed: false)
                }
            } message: { request in
                Text(pauseDownloadMessage(for: request))
            }
            .tint(DesignTokens.accent(for: .dark))
        }
        // B-860 PR 2c: Ein anderes Gerät spielt dasselbe Konto. Gleicher Träger-Gedanke wie oben
        // (dunkle Fläche, dunkles Amber), aber ein eigener Alert: zwei Alerts an einem View stören sich.
        .background {
            Color.clear
            .alert(
                displacedTitle,
                isPresented: Binding(
                    get: { displacement != nil },
                    // Die Knöpfe antworten selbst; ein Alert schließt sich nicht ohne Antwort.
                    set: { _ in }
                ),
                presenting: displacement
            ) { _ in
                Button("Hier weiterschauen") { session.resumeHereAfterDisplacement() }
                Button("Schließen", role: .cancel) { session.dismissDisplacement() }
            } message: { _ in
                Text("Der Zugang erlaubt nur eine Wiedergabe. Hier weiterschauen holt ihn zurück; dort hält die Wiedergabe dann an.")
            }
            .tint(DesignTokens.accent(for: .dark))
        }
        // B-860 PR 3a: Hinweis vor dem Start (ein anderes eigenes Gerät belegt das Konto) — eigener Träger wie
        // oben. „Abspielen“ zuerst (primär); „Abbrechen“ schließt den Player ohne Sperre, wie bei B-859.
        .background {
            Color.clear
            .alert(
                foreignStartTitle,
                isPresented: Binding(get: { session.foreignStartRequest != nil }, set: { _ in }),
                presenting: session.foreignStartRequest
            ) { request in
                Button("Abspielen") { session.answerForeignStartRequest(id: request.id, confirmed: true) }
                Button("Abbrechen", role: .cancel) {
                    session.answerForeignStartRequest(id: request.id, confirmed: false)
                }
            } message: { request in
                Text(foreignStartMessage(for: request))
            }
            .tint(DesignTokens.accent(for: .dark))
        }
        // B-860 PR 3b: Der Vorab-Satz zu „Lokales Netzwerk“ kommt im Player, solange einer sichtbar ist.
        .localNetworkConsentAlert(host: .player)
        .onChange(of: isCovered, initial: true) { _, covered in
            // B-891 PR 3b: Die Sitzung hält die Wiedergabeabsicht; die Abdeckung setzt sie
            // unabhängig vom Zustand auf „pausiert", damit kein Archiv-Übergang darunter Ton gibt.
            session.applyParentalCover(covered)
        }
        .reportsPlaybackBegan(of: session, isCovered: isCovered, to: onPlaybackBegan)
        .onChange(of: scenePhase) { _, newPhase in
            // B-420: Engines ohne System-PiP (VLC, ADR 0003) würden dank des für AVKit-PiP
            // nötigen Audio-Background-Modes beim App-Wechsel unsichtbar weiterspielen —
            // Ton läuft, kein Bild, kein Weg zurück. Deshalb beim Backgrounding pausieren;
            // AVKit verwaltet Hintergrund/PiP selbst und bleibt unangetastet.
            session.scenePhaseChanged(newPhase.playerSceneActivity)
        }
        #if os(iOS)
        .onChange(of: horizontalSizeClass) { oldClass, newClass in
            logSizeClassTransition(axis: "horizontal", from: oldClass, to: newClass)
            AppOrientationLock.refreshOrientationMaskForTraitChange()
        }
        .onChange(of: verticalSizeClass) { oldClass, newClass in
            logSizeClassTransition(axis: "vertical", from: oldClass, to: newClass)
            AppOrientationLock.refreshOrientationMaskForTraitChange()
        }
        #endif
        #if os(iOS)
        .onChange(of: session.controlsRevealRequest) {
            controlsVisible = true
            controlsInteractionRevision += 1
        }
        #endif
        .onDisappear {
            #if os(iOS)
            AppOrientationLock.endPlayerPresentation()
            #endif
            session.handleDisappear(isPiPActive: isPiPActive)
        }
        #if os(iOS)
        .statusBarHidden()
        #endif
        #if os(tvOS)
        .onExitCommand { dismiss() }
        // Persistente tvOS-Kommandos am Screen-Root (B-529/B-582) — Rümpfe in
        // `PlayerScreen+ZapCommands.swift`, samt Begründung.
        .onPlayPauseCommand { handleRootPlayPause() }
        .onMoveCommand { handleHiddenControlsSeek($0) }
        #endif
    }
}

extension PlayerScreenContent {
    // MARK: - Phasen-Ansichten (Lade-/Fehler-/Top-Bar)

    /// Lade-Ansicht (Phase `.resolving`, `body`s Switch in `PlayerScreen.swift`) — `@ViewBuilder`
    /// hält die zwei Geschwister-Views (`ProgressView` + `playerTopBar`) flach im ZStack, exakt
    /// wie zuvor inline in `body`. Nicht mehr `private` (B-533④ Task 7) — `body` ruft dies auf.
    @ViewBuilder
    var resolvingContent: some View {
        ProgressView()
            .tint(.white)
            .accessibilityLabel(Text("Wird geladen…"))
        // Auch beim Laden erreichbar: ein hängender Provider (Antwort weder Erfolg noch
        // Fehler, URLSession-Timeout 60s+) darf den Nutzer nicht auf einem schwarzen
        // Vollbild ohne Ausweg einsperren (fullScreenCover kennt kein Swipe-to-Dismiss).
        playerTopBar
    }

    /// Fehler-Ansicht (Phase `.failed`, `body`s Switch in `PlayerScreen.swift`). Nicht mehr
    /// `private` (B-533④ Task 7) — `body` ruft dies auf.
    func failedContent(_ failure: PlayerFailure) -> some View {
        PlayerPlaybackErrorView(
            message: failure.localizedMessage,
            onRetry: retryTapped, // B-908 P4e-2 (W2): entwertet die Fehleraktion synchron
            onDismiss: { dismiss() },
            // B-891 F3: Scheitert „von vorn", führt der Hauptknopf zurück zu Live.
            onReturnToLive: failure.isArchiveUnavailable ? { session.returnToLive() } : nil,
            // B-908 P4e-2: gebunden an die Fehleridentität des Zeichnens (`PlayerScreen+OtherVersion.swift`).
            onChooseOtherVersion: chooseOtherVersionAction()
        )
    }

    /// Nicht mehr `private` (B-533④ Task 7) — `resolvingContent` oben und `body`s iOS-Zweig in
    /// `PlayerScreen.swift` verwenden dies.
    var playerTopBar: some View {
        PlayerTopBar(
            title: session.currentItem.playerTitle,
            onDismiss: { dismiss() }
        )
    }

    #if os(iOS)
    /// Diagnose für Duo-/Split-Übergänge: Size-Class darf den Stream nicht neu starten (B-815).
    /// Kein Teardown hier — nur Log + Orientierungs-Masken-Refresh über den Aufrufer.
    func logSizeClassTransition(
        axis: String,
        from oldClass: UserInterfaceSizeClass?,
        to newClass: UserInterfaceSizeClass?
    ) {
        guard oldClass != newClass else { return }
        Log.orientation.info(
            """
            player-size-class axis=\(axis, privacy: .public) \
            from=\(Self.sizeClassToken(oldClass), privacy: .public) \
            to=\(Self.sizeClassToken(newClass), privacy: .public) \
            phase=\(Self.phaseToken(session.phase), privacy: .public)
            """
        )
    }

    private static func sizeClassToken(_ value: UserInterfaceSizeClass?) -> String {
        switch value {
        case .compact: "compact"
        case .regular: "regular"
        case .none: "nil"
        @unknown default: "unknown"
        }
    }

    private static func phaseToken(_ phase: PlayerSessionModel.Phase) -> String {
        switch phase {
        case .resolving: "resolving"
        case .playing: "playing"
        case .failed: "failed"
        case .displaced: "displaced"
        case .waitingForProvider: "waitingForProvider"
        }
    }
    #endif

    // MARK: - Gravity + Retry

    /// Doppeltipp: immer nur Einpassen ↔ Füllen (B-470) — verlässt Ratio/Strecken. Nicht mehr
    /// `private` (B-533④ Task 7) — `body` in `PlayerScreen.swift` verwendet dies.
    func toggleFitFillGravity() {
        session.toggleFitFillGravity()
    }

    // `handleDisappear()` selbst liegt seit B-777 in `PlayerScreen+Disappear.swift`
    // (Dateilängen-/Funktionslängen-Gate).

    /// Die oberste Overlay-Ebene des Players: das Countdown-Angebot, sobald der Ende-Zweig eine
    /// nächste Folge gefunden hat.
    @ViewBuilder
    var autoplayCountdownLayer: some View {
        if let prompt = session.autoplayPrompt {
            AutoplayCountdownOverlay(
                entry: prompt,
                onPlayNow: { session.advanceToNextEpisode(prompt) },
                onCancel: {
                    // Produktnaher Default: Der Stream ist zu Ende — ein stehender
                    // Player mit toter Engine wäre eine Sackgasse. Abbrechen schließt zur
                    // Detailansicht, konsistent mit dem Staffelende-Entscheid.
                    session.cancelAutoplayAndDismiss()
                }
            )
        }
    }

    #if os(tvOS)

    /// Holt die sichtbaren VLC-Controls zurück und startet deren Inaktivitätszähler neu.
    ///
    /// **Der einzige Einblend-Pfad auf tvOS** — Select auf der Videofläche, die Hardware-
    /// Play/Pause-Taste und das Spulen bei ausgeblendeten Controls laufen alle hier durch.
    /// Deshalb endet hier auch die Zap-Folge: Ohne das blieb `isActive`
    /// nach einem bewussten Einblenden stehen. Die Controls hätten sich nach 3,5 s wieder
    /// weggeblendet, und das nächste `.loading` des noch laufenden Senderwechsels wäre
    /// unterdrückt worden — der Nutzer hätte die Bedienung ausdrücklich geholt und sie wäre
    /// stumm wieder verschwunden. Ein bewusstes Einblenden beendet die Folge; ein danach
    /// gestarteter Zap beginnt über `beginSequence()` eine neue.
    func revealControls() {
        controlsVisible = true
        controlsInteractionRevision += 1
        session.zap.userRevealedControls()
    }

    /// B-529: Persistenter tvOS-Trigger für die VLC-Controls. Sie blenden nach 3,5 s aus und waren
    /// auf tvOS nicht zurückzuholen — der Wieder-Einblenden-Toggle war iOS-only, und der einzige
    /// tvOS-Pfad lag am Controls-Container, der bei `opacity 0` aus der Fokus- und Kommandokette
    /// fällt (toter Pfad). Die Hardware-Play/Pause-Taste routet fokus-unabhängig am Screen-Root:
    /// sie holt die Controls zurück UND schaltet play/pause. AVKit hat native Controls und bleibt
    /// unberührt.
    ///
    /// **Während des Autoplay-Countdowns schweigen beide Wurzel-Kommandos:**
    /// Sie hängen am Screen-Root und liefen deshalb an dem `.disabled` vorbei, mit dem die
    /// Wiedergabefläche für den Countdown aus der Fokuskette genommen wird. Auf dem VLC-Pfad hätte
    /// die Play/Pause-Taste die eben beendete Folge neu gestartet — und das folgende `.playing`
    /// hätte das Countdown-Angebot stillschweigend geräumt, also die fokussierten Aktionen „Jetzt
    /// abspielen"/„Abbrechen" umgangen. Das Seiten-Spulen unten hat dieselbe Struktur und wird
    /// deshalb mitgesperrt, statt denselben Fund später ein zweites Mal zu bekommen. Der Ausweg
    /// bleibt: „Abbrechen" im Overlay und die Menü-Taste (`onExitCommand`) sind unberührt.
    func handleRootPlayPause() {
        guard session.autoplayPrompt == nil else { return }
        guard let engine = session.engine, !(engine is AVKitPlaybackEngine) else { return }
        revealControls()
        session.togglePlayback()
    }

    /// B-582: Nimmt die Richtungskommandos an der Screen-Wurzel entgegen. Was sie tut, entscheidet allein die Tabelle
    /// `SkipOfferRootCommandPolicy` (Fokus in der Kapsel, Sichtbarkeit der Bedienung): Ohne Kapselfokus spult die
    /// Wurzel nur bei ausgeblendeten Controls, sonst hat der fokussierte Scrubber das Kommando schon behandelt und
    /// derselbe Druck würde zweimal spulen. Ein Einzelknopf spult immer, eine Kapsel mit zwei Knöpfen nie. Der
    /// erste Druck blendet ein UND spult bereits (Produktentscheid).
    func handleHiddenControlsSeek(_ direction: MoveCommandDirection) {
        guard session.autoplayPrompt == nil else { return }
        guard let engine = session.engine, !(engine is AVKitPlaybackEngine) else { return }
        // B-891 PR 5: Zeitversetzt spult Links/Rechts wie beim Film, statt zu zappen (F4).
        if session.currentItem.kind == .live, session.archivePlayback == nil {
            handleHiddenControlsZap(direction)
            return
        }
        guard let rootDirection = SkipOfferRootDirection(direction) else { return }
        let command = SkipOfferRootCommandPolicy.command(
            for: rootDirection, capsuleFocus: capsuleFocus, controlsVisible: controlsVisible
        )
        switch command {
        case .none:
            return
        case .reveal:
            revealControls()
        case .seek(let seekDirection):
            session.noteUserSeek()
            revealControls()
            seekRequestRevision += 1
            pendingSeekRequest = PlayerSeekRequest(direction: seekDirection, revision: seekRequestRevision)
        }
    }

    /// B-562: Links/Rechts zappt nur bei ausgeblendeten Controls. Der Klick blendet weiter ein.
    /// `isZapCommandAllowed` **plus** die Regel, die es nur hier gibt: Bei sichtbaren Knöpfen
    /// gehören Links und Rechts der Fokusnavigation. Genau deshalb steht sie an diesem Pfad und
    /// nicht an der allgemeinen Erlaubnis — Wisch und VoiceOver-Aktionen konkurrieren nicht mit
    /// dem Fokus und dürfen davon nicht mitgesperrt werden.
    private var isRemoteZapCommandAllowed: Bool {
        session.zap.isRemoteZapCommandAllowed(
            settingEnabled: allowsLiveZap,
            controlsVisible: controlsVisible
        )
    }

    private func handleHiddenControlsZap(_ direction: MoveCommandDirection) {
        guard isRemoteZapCommandAllowed else { return }
        let zapDirection: LiveZapWindow<CachedChannelSnapshot>.Direction
        switch direction {
        case .left:
            zapDirection = .previous
        case .right:
            zapDirection = .next
        default:
            return
        }
        session.zap.requestZapNeighbor(
            zapDirection,
            settingEnabled: allowsLiveZap,
            controlsVisible: controlsVisible
        )
    }

    #endif
}

extension PlayerScreenContent {
    /// Das verdrängende Gerät, solange der Player in der Phase „verdrängt“ steht.
    fileprivate var displacement: PlaybackDisplacement? {
        if case let .displaced(displacement) = session.phase { return displacement }
        return nil
    }

    /// Nennt das Gerät, das jetzt spielt (Anzeigename, z. B. „iPad“). Nie in Protokollen.
    fileprivate var displacedTitle: String {
        let name = displacement?.deviceName ?? ""
        return String(localized: "Läuft jetzt auf ‚\(String(name))‘")
    }

    /// Titel des Hinweises vor dem Start; der Name kommt von der Gegenstelle und wird nur angezeigt.
    fileprivate var foreignStartTitle: String {
        let name = session.foreignStartRequest?.deviceName ?? ""
        return session.foreignStartRequest?.kind == .download
            ? String(localized: "Lädt gerade auf ‚\(String(name))‘")
            : String(localized: "Läuft gerade auf ‚\(String(name))‘")
    }

    fileprivate func foreignStartMessage(for request: ForeignStartRequest) -> String {
        request.kind == .download
            ? String(localized: "Abspielen kann den Download dort unterbrechen.")
            : String(localized: "Abspielen unterbricht die Wiedergabe dort.")
    }

    /// Der Verlust steht im Satz, damit die Entscheidung informiert fällt (B-859). Kein Wort über
    /// mögliches Stocken (Nutzerentscheid 2026-11-03).
    fileprivate func pauseDownloadMessage(for request: PauseDownloadRequest) -> String {
        if request.resumable {
            return String(localized: "Der Download läuft danach an der gleichen Stelle weiter.")
        }
        let percentText = (Double(request.percent) / 100).formatted(.percent)
        return String(localized: "Der Download (\(String(percentText))) beginnt danach von vorn.")
    }
}
