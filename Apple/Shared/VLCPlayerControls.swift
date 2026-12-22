import IPTVDesignSystem
import IPTVPlayerSession
import IPTVModels
import IPTVPlayback
import IPTVEPG
import IPTVSync
import SwiftUI
import SwiftData

/// Bedienebene des VLC-Pfads (VLC-Controls v2).
/// VLC hat (anders als AVKit) keine eingebaute Steuerleiste — deshalb selbst gezeichnet:
/// Scrubber (VOD), ±10s, Play/Pause, Format-Umschalter, Track-Menü (iOS). `TimelineView`
/// pollt `engine.playbackTime` im Sekundentakt (kein neuer Publisher am Protokoll);
/// Live-Kanäle zeigen weiterhin keine Zeit-UI (`time` bleibt `nil`).
///
/// Sichtbarkeit (`controlsVisible`) besitzt der `PlayerScreen`; der Auto-Hide-Timer lebt hier:
/// 3,5 s Inaktivität bei laufender Wiedergabe blenden aus, Pause/Scrubbing halten wach. Die
/// Leiste wird nur per `opacity` ausgeblendet, nie aus der Hierarchie entfernt — auf tvOS
/// behielte sonst kein Control den Fokus und die Remote-Commands (Play/Pause, Spulen) stürben mit.
///
/// B-533④ Task 3: Der tvOS-Zweig rendert seit dieser Task das 8b-Overlay (`TVPlayerOverlay`,
/// Scrim/Kopfzeile/Amber-Scrubber/Chips) statt des früheren Glass-Karten-Layouts — Auto-Hide,
/// `bump()`, `controlsInteractionRevision` und Track-Refresh bleiben unverändert HIER (B-529).
/// B-533④ Task 4: `tvOSOverlay(time:)` (Panels „Audio & Untertitel"/„Info") liegt in
/// `TVPlayerPanels.swift` (Datei-Längen-Gate) — deshalb sind einige Member unten NICHT `private`.
/// B-533⑤ Task 1: Der iOS-Zweig rendert seit dieser Task analog das 11a-Overlay
/// (`PhonePlayerOverlay`, Scrim/Center-Cluster/Amber-Scrubber/Pill) statt der früheren Glass-Karte
/// (`scrubberRow`/`controlsRow`) — Auto-Hide, `bump()`, `PlaybackScrubState` und die ±10s-Klemm-
/// Logik bleiben unverändert HIER, nur das Layout wandert nach `PhonePlayerOverlay.swift` aus
/// (gleiches Muster wie ④/tvOS). Die X-Schließen-Aktion ersetzt seit dieser Task die bisherige
/// `PlayerTopBar` im VLC-Playing-Zustand (`PlayerScreen.swift`, dort nur noch Lade-/Fehlerphase) —
/// derselbe Dismiss-Callback kommt über `PlayerPlaybackSurface.onDismiss` durchgereicht, kein
/// neuer Schließen-Weg (s. `onDismiss`-Feld unten).
/// B-533⑤ Task 2: `iosOverlay(time:)` (Pille → `PhonePlayerTrackSheet`, Handoff #11b) liegt analog
/// zu `tvOSOverlay(time:)` in einer eigenen Datei (`PhonePlayerTrackSheet.swift`, Datei-Längen-Gate
/// wie bei `TVPlayerPanels.swift`) — deshalb sind `isTrackSheetOpen`/`reduceMotion` unten NICHT
/// `private`. Das frühere System-`Menu` (`trackMenu`, Task 1) inkl. der 15-s-Lese-Schonfrist ist
/// restlos entfernt: das Sheet beobachtet sein eigenes Öffnen direkt (echter Zustand statt der
/// `simultaneousGesture`-Krücke ums `Menu`), Auto-Hide pausiert dafür vollständig, solange
/// `isTrackSheetOpen` ist (Muster `openPanel` s. u.), statt nur verlängert zu werden.
struct VLCPlayerControls: View {
    let engine: VLCPlaybackEngine
    let item: PlayableItem
    let playbackState: PlaybackState
    @Binding var controlsVisible: Bool
    /// Gemeinsamer Spiegel mit `PlayerScreen` — Doppeltipp und Button bleiben synchron (B-470).
    @Binding var gravity: VideoGravity
    /// B-533④ Task 2-4: Poster/Kategorie/Kurzbeschreibung fürs 8b-Overlay + `TVPlayerInfoPanel`
    /// (`summary`, s. `tvOSOverlay(time:)` in `TVPlayerPanels.swift`).
    let context: PlayerOverlayContext?
    /// Live-Kontext für Sendername und EPG im iOS-Overlay. Er wird ausschließlich gelesen;
    /// Kanalwechsel im Player ist bewusst als V2-Feature zurückgestellt.
    let zapController: PlayerZapController?
    let canZap: Bool
    /// B-529: jede Root-Play/Pause-Interaktion erhöht diese Revision und setzt den Auto-Hide-Timer SYNCHRON zurück (`PlayerScreen`s Root-`.onPlayPauseCommand` kann `scheduleAutoHide` nicht direkt rufen) —
    /// ohne Reset könnte der 3,5-s-Timer feuern, BEVOR VLC den neuen `.paused`-Zustand asynchron meldet, und die Controls blieben im Pausenzustand versteckt.
    let controlsInteractionRevision: Int
    /// B-582: Spul-Anforderung der Screen-Wurzel, wenn die Controls ausgeblendet sind — dann ist
    /// der Scrubber nicht fokussiert und seine eigenen Move-Kommandos erreichen ihn nie. Wie
    /// `context`/`zapController` unbedingt deklariert, aber nur im tvOS-Zweig gelesen.
    let pendingSeekRequest: PlayerSeekRequest?
    /// B-891 PR 3b: Pause/Wiedergabe über die Sitzung — sie hält die Wiedergabeabsicht, die
    /// jeder Archiv-Übergang respektiert (Plan 10.2).
    let onTogglePlayback: () -> Void
    /// B-891 PR 4/5: „von vorn" (Angebot oder zeitversetzt). Beide `nil` ohne Gate oder Angebot —
    /// dann zeichnet die Bedienung exakt wie vorher, auf beiden Plattformen.
    let archiveControls: ArchiveControlsState?
    let archiveActions: ArchiveControlActions?
    /// B-533⑤ Task 1: derselbe Dismiss-Callback, den `PlayerPlaybackSurface` bereits für die
    /// Fehleransicht besitzt — wie `context`/`zapController` unconditional deklariert, aber NUR im
    /// iOS-Zweig gelesen (`PhonePlayerOverlay`s X-Button). tvOS schließt weiterhin über
    /// `.onExitCommand` am `PlayerScreen`-Root, kein zweiter Schließen-Weg.
    let onDismiss: () -> Void
    /// B-562: während einer versteckten Zap-Folge darf B-603 die Knöpfe nicht automatisch zeigen.
    let suppressLoadingAutoReveal: Bool
    let onSelectChannel: ((Int) async -> Bool)?
    let onCancelChannelSelection: (() -> Void)?
    /// B-717: dieselbe Flächen-Geste wie auf der versteckten Videofläche — sonst liegt das Overlay darüber.
    let allowsSurfaceZap: Bool
    let onSurfaceGesture: ((PlayerSurfaceGestureDecision) -> Void)?

    @Environment(\.modelContext) var modelContext

    #if os(iOS)
    /// Unabhängiger EPG-Pfad für Live-Starts außerhalb der Gruppenliste (Favoriten, Suche usw.).
    /// Der frühere Zap-Controller bleibt für tvOS separat bestehen; V1 zappt auf iOS nicht.
    @State var liveEPGStore: NowNextViewStore?
    #endif

    /// Scrub-Zustand lebt hier, nicht im Screen — nur der Scrubber braucht ihn. NICHT `private`
    /// (wie `audioTracks` unten): seit B-533⑤ Task 2 gelesen/geschrieben aus `iosOverlay(time:)` in
    /// `PhonePlayerTrackSheet.swift`.
    @State var scrubState = PlaybackScrubState()
    /// Track-Listen werden beim Sichtbarwerden und beim ersten `.playing` gelesen — VLC kennt sie
    /// erst kurz nach Wiedergabestart. Bewusst NICHT `private`, s. `openPanel`-Doku unten.
    @State var audioTracks: [MediaTrackChoice] = []
    @State var subtitleTracks: [MediaTrackChoice] = []
    /// B-669: angezeigtes Wiedergabetempo (beide Plattformen). Aus demselben Grund State wie die
    /// Spur-IDs weiter unten — bei offener Auswahl löst `bump()` keinen Re-Render aus, ein direkt
    /// aus der Engine gelesener Wert bliebe also auf der alten Stufe stehen. Beim Öffnen der
    /// Auswahl aus der Engine geseedet, danach von der Auswahl selbst mitgeführt.
    @State var selectedPlaybackRate: PlaybackRateChoice = .normal
    @State private var autoHideTask: Task<Void, Never>?
    #if os(tvOS)
    /// Offenes tvOS-Panel (`nil` = keins, B-533④ Task 4). NICHT `private` — ebenso `bump()`/
    /// `refreshTracks()`/`togglePlayback()`/`seek(direction:)`: Begründung in `TVPlayerPanels.swift`.
    @State var openPanel: TVPlayerPanel?
    /// B-582: Stufenzähler für das gestufte Spulen. Reiner Wertetyp aus `IPTVPlayback`, damit die
    /// Stufenlogik ohne Player testbar bleibt; hier lebt nur der Zustand.
    @State private var seekAccelerator = SeekAccelerator()
    /// Vorzeichenbehaftete Sprungweite des letzten Spulbefehls — treibt das Stufen-Abzeichen im
    /// Overlay. `nil` blendet es aus. NICHT `private` (wie `openPanel`, SE-0169): gelesen aus
    /// `tvOSOverlay(time:)` in `TVPlayerPanels.swift`.
    @State var seekFeedback: TimeInterval?
    @State private var seekFeedbackTask: Task<Void, Never>?
    /// Die Ruhepause nach dem letzten Spulbefehl ist um. Das Abzeichen bleibt trotzdem stehen,
    /// solange die Engine noch nicht am Ziel ist (`shownSeekFeedback`).
    @State private var seekFeedbackExpired = true

    /// Was das Overlay als Sprung-Abzeichen zeigt: die letzte Sprungweite, bis die Ruhepause um
    /// UND die Sprungentscheidung der Engine gefallen ist (Landung am Ziel oder nachgewiesenes
    /// Abspielen woanders). So sieht man bei einem langsamen Sprung, dass noch gesprungen wird. Gelesen im Sekundentakt des Overlays; NICHT `private` (SE-0169).
    var shownSeekFeedback: TimeInterval? {
        seekFeedbackExpired && !engine.isAwaitingSeekLanding ? nil : seekFeedback
    }
    #endif
    #if os(iOS)
    /// Offenes iOS-Sheet „Audio & Untertitel" (B-533⑤ Task 2). NICHT `private` — gelesen/
    /// geschrieben aus `PhonePlayerTrackSheet.swift` (`iosOverlay(time:)`/`openTrackSheet()`/
    /// `closeTrackSheet()`), gleiches Muster wie `openPanel` oben.
    @State var isTrackSheetOpen = false
    @State var isChannelListOpen = false
    /// B-890: Blatt „Informationen zur Sendung" (dritter Blattzustand). Nicht `private`, gelesen
    /// aus `PhonePlayerProgrammeInfoControls.swift`.
    @State var isProgrammeInfoOpen = false
    /// Aktive Audio-/Untertitel-Wahl fürs offene Track-Sheet: SwiftUI-State statt
    /// direktem `engine.currentAudioSelection`-Lesen. `bump()` löst bei offenem Sheet KEINEN Re-Render
    /// aus (Auto-Hide pausiert), sodass das Häkchen sonst auf der alten Zeile bliebe. Beim Öffnen aus
    /// der Engine geseedet (`openTrackSheet()`), bei Auswahl mitgeführt → Häkchen folgt sofort.
    /// `.off`/`.unknown` statt eines Sonderindex (B-930 D1). NICHT `private`, geschrieben aus `PhonePlayerTrackSheet.swift`.
    @State var selectedAudioSelection: TrackSelection = .unknown
    @State var selectedSubtitleSelection: TrackSelection = .off
    /// Reduce-Motion-Flag fürs Sheet-Ein-/Ausblenden — ebenfalls NICHT `private`, aus demselben
    /// Grund wie `isTrackSheetOpen`.
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    #endif
    @Environment(\.onPlayerUserSeek) var onPlayerUserSeek

    private static let autoHideDelay: Duration = .seconds(3.5)

    /// Der plattformabhängige Inhalt als EIGENER Baustein — nicht direkt in `body`.
    ///
    /// Grund: `body` trägt eine lange Modifier-Kette (`.task`, mehrere `.onChange`,
    /// `.onDisappear`). Steht die `#if`-Weiche unmittelbar in `body`, entstehen zwei getrennte
    /// Ausdrücke und die Kette hängt an keinem davon — der Übersetzer lehnt das ab. Hier gekapselt
    /// bleibt `body` ein einziger Ausdruck, und die Kette gilt wie bisher für beide Plattformen.
    @ViewBuilder
    private var platformOverlay: some View {
        #if os(tvOS)
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            tvOSOverlay(time: overlayTime)
        }
        #else
        iosOverlay()
        #endif
    }

    /// **Der Sekundentakt liegt seit B-732 NICHT mehr um den ganzen Inhalt.**
    ///
    /// Er umschloss bis dahin alles, was diese Bedienung zeichnet — auch die beiden Sheets, und
    /// damit die Senderliste mit ihren 95 Zeilen. Jeder Tick erklärte diesen Teilbaum für
    /// ungültig, und SwiftUI musste die ganze Liste neu vermessen: nicht neu bauen, aber jede
    /// sichtbare Zeile neu ausmessen. Am Gerät gemessen (iPhone Air, 2026-08-24): fortlaufende
    /// `graphInvalidation`/`propagate_dirty` und eine Komplett-Auslegung der Player-Oberfläche,
    /// die im flüssig scrollenden Vergleichsfall praktisch nicht vorkommt.
    ///
    /// Auf tvOS bleibt der Takt bewusst an derselben Stelle: Dort steckt kein Sheet im Teilbaum,
    /// und ein Umbau ohne Befund wäre eine Verhaltensänderung ohne Anlass.
    var body: some View {
        platformOverlay
        // B-529: Der frühere Container-`.onPlayPauseCommand` lag auf einer
        // Ansicht, die bei `opacity 0` (Auto-Hide) aus der Fokus-/Kommandokette fällt — die
        // Hardware-Play/Pause-Taste war dann wirkungslos und die Controls nicht mehr einzublenden.
        // Der Handler sitzt jetzt persistent am `PlayerScreen`-Root (dorthin propagiert das Kommando
        // auch bei fokussiertem Button): play/pause wirkt fokus-unabhängig UND holt die Controls
        // zurück. Das Links/Rechts-Spulen hängt auf tvOS seit B-533④ Task 3 am fokussierten
        // Scrubber in `TVPlayerOverlay` (`onSeek`), nicht mehr an diesem Play/Pause-Button.
        .task {
            gravity = engine.videoGravity
            refreshTracks()
            scheduleAutoHide()
        }
        .onChange(of: controlsVisible) {
            if controlsVisible { refreshTracks() }
            scheduleAutoHide()
        }
        // B-891 PR 4/5: Angebot beim Einblenden neu berechnen (beide Plattformen, s. unten).
        .archiveOfferRefresh(active: controlsVisible && item.kind == .live, actions: archiveActions)
        // B-907: Der Überspringen-Knopf weicht jeder Fläche über dem Video (dieselben Zustände wie die Overlays).
        .reportsCoveringSurface(coversVideoWithSurface)
        .onChange(of: playbackState) {
            if playbackState == .playing { refreshTracks() }
            // B-603 (Produktentscheid des Users): Gerät ein laufender Stream ins Stocken, während
            // die Controls ausgeblendet sind, bliebe der Ladezustand unsichtbar — der Bildschirm
            // stünde einfach still. Der Auto-Hide beendet sich hier von selbst, weil er nur bei
            // `.playing` ausblendet. Kein Kurz-Aufblitzen bei gesunden Streams: `PlaybackState-
            // Resolver` unterdrückt `.buffering` bereits, solange Bild oder Wiedergabe laufen.
            if PlaybackControlDisplayState(playbackState) == .loading,
               !suppressLoadingAutoReveal || controlsVisible {
                controlsVisible = true
            }
            scheduleAutoHide()
        }
        .onChange(of: scrubState.isActive) {
            scheduleAutoHide()
        }
        // B-529: Root-Play/Pause setzt den Auto-Hide-Timer synchron zurück.
        .onChange(of: controlsInteractionRevision) {
            scheduleAutoHide()
        }
        #if os(iOS)
        // Ein Gruppenstart baut den Zap-Controller erst nach der ersten Overlay-Renderphase.
        // Der Zustandsanteil im Schlüssel beendet dann den zuvor gestarteten direkten EPG-Loop
        // und startet ihn mit dem Controller neu — ohne eine zweite, ungenutzte Abfrage zu lassen.
        .task(id: "\(item.id)|\(zapController == nil ? "direct" : "grouped")") {
            await loadLiveEPGIfNeeded()
        }
        #endif
        #if os(tvOS)
        // B-890: Auf dem Apple TV fehlte ein Takt, der die Live-EPG-Daten beim
        // natürlichen Sendungswechsel nachlädt — geladen wurde nur bei Start und Senderwechsel.
        // Info-Chip und -Panel zeigten dann nach Sendungsende weiter die alte Sendung. Die Schleife
        // hängt am Player selbst (läuft also auch bei offenem Panel und ausgeblendeter Bedienung)
        // und nutzt die Ablaufprüfung des Caches: Geladen wird nur, wenn der Eintrag abgelaufen
        // ist. Gegenstück auf dem iPhone: die Schleife in `PhonePlayerLiveOverlay`.
        .task(id: "\(item.id)|\(zapController == nil ? "direct" : "grouped")") {
            guard item.kind == .live, let zapController else { return }
            while !Task.isCancelled {
                await zapController.refreshCurrentEPGIfNeeded()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: openPanel) {
            scheduleAutoHide()
        }
        // B-582: Spulen bei ausgeblendeten Controls. Die Wurzel blendet sie ein und schickt die
        // Richtung hierher; gespult wird über denselben Weg wie am fokussierten Scrubber, damit
        // die Stufenlogik durchgehend dieselbe bleibt.
        .onChange(of: pendingSeekRequest) { _, request in
            guard let request else { return }
            performSeek(direction: request.direction)
        }
        #endif
        #if os(iOS)
        .onChange(of: isTrackSheetOpen) {
            scheduleAutoHide()
        }
        .onChange(of: isChannelListOpen) {
            scheduleAutoHide()
        }
        .onChange(of: isProgrammeInfoShown) {
            // Verschwindet die laufende Sendung, bleibt das Blatt nicht „heimlich offen".
            if !isProgrammeInfoShown { isProgrammeInfoOpen = false }
            scheduleAutoHide()
        }
        #endif
        .onDisappear {
            autoHideTask?.cancel()
            autoHideTask = nil
            #if os(tvOS)
            seekFeedbackTask?.cancel()
            seekFeedbackTask = nil
            #endif
        }
    }

    // MARK: - Auto-Hide

    /// 3,5 s Inaktivität bei laufender Wiedergabe blenden aus; Pause und Scrubbing halten wach.
    /// tvOS-Panels und das iOS-Sheet „Audio & Untertitel" pausieren zusätzlich vollständig,
    /// solange sie geöffnet sind; Schließen stößt per `onChange` neu an.
    private func scheduleAutoHide(after delay: Duration = autoHideDelay) {
        autoHideTask?.cancel()
        #if os(tvOS)
        guard openPanel == nil else { return }
        #endif
        #if os(iOS)
        let sheetOpen = isTrackSheetOpen || isChannelListOpen || isProgrammeInfoShown
        #else
        let sheetOpen = false
        #endif
        guard PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: controlsVisible,
            playbackState: playbackState,
            isScrubbing: scrubState.isActive,
            isSheetOpen: sheetOpen
        ) else { return }
        autoHideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
        }
    }

    /// Jede Bedienung resettet den Auto-Hide-Timer.
    func bump() {
        controlsVisible = true
        scheduleAutoHide()
    }

    func refreshTracks() {
        audioTracks = engine.audioTracks
        subtitleTracks = engine.subtitleTracks
    }

    func togglePlayback() {
        onTogglePlayback()
    }

    #if os(iOS)
    /// Lädt Now/Next für den tatsächlich spielenden Live-Kanal. Gruppenstarts bringen bereits
    /// ihren `zapController` mit; alle anderen Einstiege erhalten hier denselben Anzeigeinhalt,
    /// ohne ein Senderfenster oder Zappen zu aktivieren.
    func loadLiveEPGIfNeeded() async {
        // B-707: Dieser Einstieg verlangte bis hierher eine Kennung und wies
        // Sender ohne eine solche komplett ab — ausgerechnet der Fall, für den B-707 gebaut wurde.
        // Er benutzt jetzt denselben Schlüssel wie die vier übrigen Bildschirme, Sendername
        // inklusive; der Titel des Items IST bei Live der Sendername.
        guard item.kind == .live, zapController == nil,
              let sourceID = item.sourceID,
              let lookup = item.epgChannelLookup else {
            liveEPGStore = nil
            return
        }
        let store = NowNextViewStore(
            container: modelContext.container, sourceID: sourceID, includingDescription: true
        )
        liveEPGStore = store
        while !Task.isCancelled {
            await store.loadIfNeeded(lookup, at: .now)
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                return
            }
        }
    }
    #endif

    #if os(iOS)
    /// ±10s-Klemm-Logik (unverändert gegenüber der früheren `skipButton`-Funktion) — nur noch als
    /// reine Aktion, das Button-Layout selbst baut seit B-533⑤ Task 1 `PhonePlayerOverlay`. NICHT
    /// `private` (wie `finishScrubbing` unten): seit B-533⑤ Task 2 aufgerufen aus
    /// `iosOverlay(time:)` in `PhonePlayerTrackSheet.swift` — Zugriff über Dateigrenzen hinweg
    /// braucht mindestens `internal` (SE-0169).
    func skip(seconds: TimeInterval, time: PlaybackTime?) {
        bump()
        let position = time?.position ?? 0
        // B-891: relativ über die Sitzung — sie kennt ein noch ausstehendes Ziel.
        if let archive = timeShiftedArchive {
            archive.actions.seekBy(seconds)
            return
        }
        onPlayerUserSeek()
        engine.seek(to: PlaybackControlsAutoHidePolicy.skipTarget(
            position: position, delta: seconds, duration: time?.duration
        ))
    }

    /// Wird von der Spur-Berührung und vom VoiceOver-Slider aufgerufen.
    /// Der Abschluss ist idempotent: beide Wege dürfen das Loslassen melden.
    func finishScrubbing(duration: TimeInterval) {
        guard let target = scrubState.end(duration: duration) else { return }
        if let archive = timeShiftedArchive {
            archive.actions.seek(archive.controls.clampedOffset(target, now: .now))
        } else {
            onPlayerUserSeek()
            engine.seek(to: target)
        }
        // Nach dem Seek sofort wieder Auto-Hide und sichtbare Controls synchronisieren.
        bump()
    }
    #endif

    #if os(tvOS)
    /// B-533④ Task 3: gewandert vom früheren Play/Pause-Button (8b-Redesign, Handoff) — dieselbe
    /// ±10s-Klemm-Logik, jetzt am vorfokussierten Scrubber in `TVPlayerOverlay` (`onSeek`). Liest
    /// `engine.playbackTime` bewusst frisch statt den periodisch aktualisierten `time`-Schnappschuss
    /// zu nehmen (identisch zum Vorgänger-Handler).
    ///
    /// B-582: Die feste ±10s-Weite ist einer Stufenlogik gewichen (`SeekAccelerator`) — zügig
    /// aufeinanderfolgende Befehle in dieselbe Richtung wachsen auf 30 und 60 Sekunden, eine
    /// Pause oder ein Richtungswechsel fällt auf 10 zurück. Klemmung und `bump()` sind
    /// unverändert; Fokusstruktur und Kommandopfad (B-529) bleiben ausdrücklich unangetastet.
    func seek(direction: MoveCommandDirection) {
        let seekDirection: SeekAccelerator.Direction
        switch direction {
        case .left:
            seekDirection = .backward
        case .right:
            seekDirection = .forward
        case .up, .down:
            return
        @unknown default:
            return
        }
        performSeek(direction: seekDirection)
    }

    /// Gemeinsame Ausführung für beide Wege — fokussierter Scrubber und Anforderung der Wurzel bei
    /// ausgeblendeten Controls. Dadurch teilen sich beide denselben Stufenzähler; ein Wechsel
    /// zwischen den Wegen setzt die Stufe nicht zurück.
    func performSeek(direction seekDirection: SeekAccelerator.Direction) {
        bump()
        // Monotone Uhr: `systemUptime` springt anders als die Kalenderzeit nicht bei
        // Zeitumstellung oder Netzwerk-Abgleich.
        let offset = seekAccelerator.step(direction: seekDirection, at: ProcessInfo.processInfo.systemUptime)
        // B-891 PR 5: Zeitversetzt spult die Sitzung (`seekTimeShiftedArchive`), dieselben Stufen.
        if !seekTimeShiftedArchive(by: offset) {
            let currentTime = engine.playbackTime
            let position = currentTime?.position ?? 0
            onPlayerUserSeek()
            engine.seek(to: PlaybackControlsAutoHidePolicy.skipTarget(
                position: position, delta: offset, duration: currentTime?.duration
            ))
        }
        showSeekFeedback(offset)
    }

    /// „Neu starten" ist ein Sprung ohne Stufe: Die Sprungweite des letzten Spulbefehls gehört
    /// nicht dazu und darf während des Wartens auf den Anfang nicht wieder auftauchen.
    /// NICHT `private` (SE-0169): gerufen aus `tvOSOverlay(time:)`.
    func clearSeekFeedback() {
        seekFeedbackTask?.cancel()
        seekFeedback = nil
        seekFeedbackExpired = true
        seekAccelerator.reset()
    }

    /// Zeigt die aktive Stufe an. Nach derselben Ruhepause, nach der auch der Stufenzähler
    /// zurückfällt, gilt sie als abgelaufen; ausgeblendet wird sie erst, wenn zusätzlich die
    /// Sprungentscheidung der Engine gefallen ist (`shownSeekFeedback`).
    private func showSeekFeedback(_ offset: TimeInterval) {
        seekFeedback = offset
        seekFeedbackExpired = false
        seekFeedbackTask?.cancel()
        seekFeedbackTask = Task {
            try? await Task.sleep(for: .seconds(SeekAccelerator.defaultResetDelay))
            guard !Task.isCancelled else { return }
            seekFeedbackExpired = true
            seekAccelerator.reset()
        }
    }
    #endif
}

// MARK: - B-891: „von vorn" — gemeinsam für iPhone/iPad und Apple TV

extension VLCPlayerControls {
    /// Was die Bedienung über „von vorn" zeichnet: nur bei Live und nur mit Nähten zur Sitzung
    /// (ohne Gate `nil` — dann sieht alles aus wie vor B-891).
    var overlayArchive: ArchiveControlsState? {
        item.kind == .live && archiveActions != nil ? archiveControls : nil
    }

    /// B-891 PR 4: Zeitversetzt gehen alle Sprünge über die Sitzung (sie kennt die geladene Datei).
    var timeShiftedArchive: (controls: ArchiveControlsState, actions: ArchiveControlActions)? {
        guard let archive = overlayArchive, archive.mode == .timeShifted, let archiveActions else { return nil }
        return (archive, archiveActions)
    }

    /// B-891 PR 5: Zeitversetzt spult die Sitzung relativ (sie baut auf einem noch
    /// ausstehenden Ziel auf und klemmt an Anfang und Live-Kante). `false` außerhalb des Archivs.
    func seekTimeShiftedArchive(by delta: TimeInterval) -> Bool {
        guard let archive = timeShiftedArchive else { return false }
        archive.actions.seekBy(delta)
        return true
    }

    /// B-891 PR 4: Zeitversetzt baut die Bedienung `time` aus der Sendungsstelle der Sitzung
    /// (Sekunden ab Sendungsbeginn, Dauer = Sendungslänge), sonst wie bisher aus der Engine.
    var overlayTime: PlaybackTime? {
        if let archive = timeShiftedArchive {
            guard let position = archive.actions.position() else { return nil }
            return PlaybackTime(position: position.offset, duration: position.programmeDuration)
        }
        return item.kind == .live ? nil : engine.playbackTime
    }
}

extension ArchiveControlsState {
    /// VoiceOver-Wert der Zeitleiste in Sendungszeit, z. B. „12 Minuten, 3 Sekunden von 1 Stunde"
    /// (iPhone/iPad und Apple TV gleich).
    static func spokenPlace(position: TimeInterval, duration: TimeInterval) -> String {
        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        let place = Duration.seconds(max(0, position.rounded())).formatted(style)
        let total = Duration.seconds(max(0, duration.rounded())).formatted(style)
        return String(localized: "\(String(place)) von \(String(total))")
    }
}

extension View {
    /// B-891 PR 4: Angebot „Von vorn" beim Einblenden der Bedienung neu berechnen und, solange sie
    /// offen bleibt, im 30-s-Takt der EPG-Zeile (Sendungswechsel). Ohne Naht (Gate aus) nichts.
    /// Zeitversetzt prüft die Sitzung selbst zuerst und liest dann nichts.
    func archiveOfferRefresh(active: Bool, actions: ArchiveControlActions?) -> some View {
        task(id: active) {
            guard active, let actions else { return }
            while !Task.isCancelled {
                await actions.refreshOffer()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }
}
