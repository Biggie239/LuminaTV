import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Vorausladen des nächsten Abschnitts (B-891 PR 3c, Plan K4c, 11.4–11.6 mit 12.1–12.7).**
///
/// Sobald die Übertragung der laufenden Datei A fertig ist, öffnet die Engine einen zweiten Player B
/// für den nächsten Abschnitt — pausiert, stumm, unsichtbar. Am natürlichen Ende von A übernimmt B
/// im selben Versuch: kein `resolveAttempt`-Sprung, kein Phasenwechsel, kein `.loading`. Danach
/// läuft dasselbe Anschlussfenster wie beim Anschluss auf derselben Instanz (PR 3b), bis das erste
/// Bild von B belegt ist. Ablauf:
/// 1. Eine eigene Wache fragt jede Sekunde, ob die Übertragung fertig ist (`ArchiveStandbyCapable`).
/// 2. Nur mit Absicht „spielen", aktiver Szene, ohne Abdeckung und mit Besitz wird der nächste
///    Abschnitt zum Öffnungszeitpunkt gebildet; ist er leer oder die Sendung zu Ende, gibt es kein B.
/// 3. Die Adresse wird aufgelöst; danach Generation, Versuch, Engine, Archiv und Phase prüfen.
/// 4. „Vorbereiten" mit der Generation; höchstens zwei Öffnungen je Grenze.
/// 5. Lehnt der Anbieter B ab, wird B verworfen und die Grenze gemerkt; nach zwei Grenzen in Folge
///    ist das Vorausladen für diese Player-Sitzung aus.
/// 6. Am natürlichen Ende übernimmt B (`continueAtNextArchiveSegment`); sonst wird B zuerst
///    verworfen, dann folgt der Anschluss auf derselben Instanz (K4b), danach der Neuabruf (K4a).
///
/// **Was entwertet** (neue Generation, B in der Engine verworfen — vor allem anderen): Pause,
/// Abdeckung und Hintergrund (über `setPlaybackIntent`), ein Sprung, jeder Übergang, Zap, Sperre,
/// Verdrängung und Schließen (über `invalidateArchiveSeamless`). Die Engine verwirft B zusätzlich
/// selbst an jeder Mutation (Plan 11.1) — auch bei Aufrufern, die an der Sitzung vorbei gehen.
extension PlayerSessionModel {
    struct ArchiveStandbyRuntime {
        /// Die Vorauslade-Generation. Zählt nur weiter, nie zurück.
        var epoch = 0
        var watchTask: Task<Void, Never>?
        var resolveTask: Task<Void, Never>?
        /// Die Generation, mit der B gerade in der Engine geöffnet ist; `nil` = kein B.
        var openEpoch: Int?
        /// Abschnitt und Medium von B — B beginnt genau am Ende von A.
        var segment: ArchiveTimeline.Segment?
        var media: MediaItem?
        /// Die Grenze (der Abschnitt A), auf die sich Deckel und Ablehnung beziehen.
        var boundary: ArchiveTimeline.Segment?
        var opensAtBoundary = 0
        var boundaryRefused = false
        /// Grenzen in Folge, an denen B abgelehnt wurde; eine Übernahme setzt zurück.
        var consecutiveRefusedBoundaries = 0
        /// Überlebt alles bis zum Schließen des Players (Plan 11.4 Schritt 5).
        var isDisabledForSession = false
        /// Die Fenster-Epoche der Übernahme, die gerade der Engine übergeben wird (K3). Gilt nur während des
        /// synchronen Aufrufs; danach trägt das Fenster dieselbe Epoche.
        var takeoverEpoch: Int?
    }

    static let standbyPollInterval: Duration = .seconds(1)
    /// Höchstens so viele Vorauslade-Öffnungen je Grenze (Plan 11.5).
    static let maximumStandbyOpensPerBoundary = 2
    /// Nach so vielen abgelehnten Grenzen in Folge kein Vorausladen mehr (Plan 11.4 Schritt 5).
    static let standbyRefusalsBeforeDisabling = 2

    private var standby: ArchiveStandbyRuntime {
        get { archiveRuntime.seamless.standby }
        set { archiveRuntime.seamless.standby = newValue }
    }

    // MARK: - Wache

    /// Beim ersten Bild eines Archiv-Versuchs. Nur Engines mit Vorauslade-Fähigkeit bekommen eine
    /// Wache; sie endet mit dem Versuch oder dem Archivzustand.
    func startArchiveStandbyWatch() {
        standby.watchTask?.cancel()
        standby.watchTask = nil
        guard archivePlayback != nil, !standby.isDisabledForSession,
              engine is any ArchiveStandbyCapable else { return }
        let sleep = attachedDependencies.sleep
        let attemptID = playbackAttemptID
        standby.watchTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(Self.standbyPollInterval) } catch { return }
                guard !Task.isCancelled, let self, self.playbackAttemptID == attemptID,
                      self.archivePlayback != nil else { return }
                self.evaluateArchiveStandby()
            }
        }
    }

    /// Darf B jetzt geöffnet werden? Absicht, Szene, Abdeckung, Besitz, Phase (Plan 12.2, Stelle 1).
    private var mayPrepareArchiveStandby: Bool {
        guard case .playing = phase else { return false }
        return playbackIntent == .playing && playbackState == .playing && sceneActivity == .active
            && !intentState.isCovered && holdsOwnership && !isDisplaced
    }

    /// Ein Schritt der Wache: Status von B lesen oder B öffnen.
    func evaluateArchiveStandby() {
        guard let archive = archivePlayback, archive.attemptID == playbackAttemptID,
              let engine, let standbyEngine = engine as? any ArchiveStandbyCapable,
              archiveRuntime.seamless.window == nil else { return }
        if standby.boundary != archive.segment {
            standby.boundary = archive.segment
            standby.opensAtBoundary = 0
            standby.boundaryRefused = false
        }
        if let openEpoch = standby.openEpoch {
            switch standbyEngine.archiveStandbyStatus {
            case .failed(let generation) where generation == openEpoch:
                noteArchiveStandbyRefusal()
            case .preparing(let generation) where generation == openEpoch:
                return
            case .ready(let generation) where generation == openEpoch:
                return
            default:
                // Die Engine hat B selbst verworfen (Sprung an der Sitzung vorbei, Fehler von A).
                standby.openEpoch = nil
                standby.segment = nil
                standby.media = nil
            }
            return
        }
        // E1: Hat A nie ein Bild gezeigt, wird B nicht vorbereitet (der nahtlose Wechsel wird gar nicht versucht).
        guard standby.resolveTask == nil, !standby.isDisabledForSession, !standby.boundaryRefused,
              standby.opensAtBoundary < Self.maximumStandbyOpensPerBoundary, standbyEngine.mediumShowedPicture,
              mayPrepareArchiveStandby, standbyEngine.isArchiveTransferComplete, let source,
              case let .segment(next) = ArchiveTimeline.nextSegment(
                after: archive.segment, openedAt: archiveNow(), programmeEnd: archive.programme.end
              ) else { return }
        resolveArchiveStandby(next, archive: archive, source: source, engine: engine)
    }

    private func resolveArchiveStandby(
        _ segment: ArchiveTimeline.Segment, archive: ArchivePlayback, source: SourceSnapshot,
        engine: any PlaybackEngine
    ) {
        standby.epoch += 1
        let epoch = standby.epoch
        let attemptID = playbackAttemptID
        let engineID = ObjectIdentifier(engine as AnyObject)
        let item = currentItem
        let resolve = attachedDependencies.archive.resolveURL
        let timeZone = archive.serverTimeZone
        standby.resolveTask = Task { [weak self] in
            let url = try? await resolve(item, source, segment.start, segment.minutes, timeZone)
            self?.completeArchiveStandbyResolve(
                epoch: epoch, attemptID: attemptID, engineID: engineID, segment: segment, url: url
            )
        }
    }

    /// Schritt 3–4: Ist noch alles wie beim Auslösen, wird B vorbereitet.
    private func completeArchiveStandbyResolve(
        epoch: Int, attemptID: Int, engineID: ObjectIdentifier, segment: ArchiveTimeline.Segment, url: URL?
    ) {
        // Verspätet oder entwertet (Pause, Sprung, Übergang): nichts tun.
        guard standby.epoch == epoch else { return }
        standby.resolveTask = nil
        guard let url else {
            // Keine Adresse (Schlüsselbund, Zugang): an dieser Grenze nicht mehr versuchen.
            standby.boundaryRefused = true
            return
        }
        guard let archive = archivePlayback, archive.attemptID == attemptID, attemptID == playbackAttemptID,
              archive.segment.end == segment.start, archiveRuntime.seamless.window == nil,
              let engine, ObjectIdentifier(engine as AnyObject) == engineID,
              let standbyEngine = engine as? any ArchiveStandbyCapable,
              mayPrepareArchiveStandby else { return }
        let media = archiveSegmentMedia(url: url, segment: segment)
        guard standbyEngine.prepareArchiveStandby(media, generation: epoch) else { return }
        standby.openEpoch = epoch
        standby.segment = segment
        standby.media = media
        standby.opensAtBoundary += 1
    }

    /// Schritt 5: B abgelehnt oder gescheitert.
    private func noteArchiveStandbyRefusal() {
        invalidateArchiveStandby()
        standby.boundaryRefused = true
        standby.consecutiveRefusedBoundaries += 1
        guard standby.consecutiveRefusedBoundaries >= Self.standbyRefusalsBeforeDisabling else { return }
        // Ein strenger Anbieter bekommt nicht alle paar Minuten eine abgewiesene Anfrage.
        standby.isDisabledForSession = true
        standby.watchTask?.cancel()
        standby.watchTask = nil
    }

    // MARK: - Übernahme

    /// Schritt 6–7 am bestätigten natürlichen Ende. `true`: B spielt, das Anschlussfenster ist
    /// offen. `false`: kein B übernommen — der Aufrufer verwirft B (über `invalidateArchiveSeamless`)
    /// und fällt auf K4b zurück.
    func takeOverArchiveStandbyIfReady(_ archive: ArchivePlayback, engine: any PlaybackEngine) -> Bool {
        guard let openEpoch = standby.openEpoch, let segment = standby.segment, let media = standby.media,
              segment.start == archive.segment.end,
              let standbyEngine = engine as? any ArchiveStandbyCapable else { return false }
        switch standbyEngine.archiveStandbyStatus {
        case .ready(let generation) where generation == openEpoch:
            break
        case .failed(let generation) where generation == openEpoch:
            noteArchiveStandbyRefusal()
            return false
        default:
            // Nicht bereit: verwerfen, dann K4b (Aufrufer).
            return false
        }
        guard holdsOwnership, !isDisplaced else { return false }
        let attemptID = playbackAttemptID
        let engineID = ObjectIdentifier(engine as AnyObject)
        // K3: Die Identität des neuen Fensters steht **vor** dem Engine-Aufruf fest und ist an beide Rückrufe gebunden.
        let windowEpoch = archiveRuntime.seamless.epoch + 1
        let mayStartAudio: @MainActor () -> Bool = { [weak self] in
            self?.allowsAudibleArchiveStandby(windowEpoch: windowEpoch, attemptID: attemptID, engineID: engineID) ?? false
        }
        let declined: @MainActor () -> Void = { [weak self] in
            self?.archiveStandbyDeclined(windowEpoch: windowEpoch, attemptID: attemptID, engineID: engineID)
        }
        standby.takeoverEpoch = windowEpoch
        let answer = standbyEngine.takeOverArchiveStandby(generation: openEpoch, mayStartAudio: mayStartAudio, declined: declined)
        standby.takeoverEpoch = nil
        guard answer == .taken else {
            // Die Engine hat nichts gewechselt: neues Fenster verwerfen, genau einmal neu abrufen (K3). B ist in der
            // Engine verworfen (`.noPicture`) oder wird mit dem Fenster verworfen.
            invalidateArchiveSeamless()
            refetchArchive(archive, segment: segment, rest: 0, seekTarget: nil)
            return true
        }
        standby.openEpoch = nil
        standby.segment = nil
        standby.media = nil
        standby.consecutiveRefusedBoundaries = 0
        // Neue Generation für Fenster und Vorausladen; B ist jetzt der aktive Player.
        invalidateArchiveSeamless()
        adoptArchiveSegmentInPlace(archive, segment: segment, media: media)
        archiveRuntime.seamless.window = ArchiveSeamlessWindow(
            epoch: archiveRuntime.seamless.epoch, attemptID: attemptID, engineID: engineID,
            segment: segment, stage: .switched, fromStandby: true, awaitsSwitchAck: true
        )
        armArchiveSeamlessWatch()
        return true
    }

    /// Die Prüfung, die die Engine bei der Übernahme und bei **jeder** Zustimmung der Übernahmephase fragt (Plan 12.2,
    /// Nutzerentscheid 3): Besitz, Abdeckung, aktuelle Absicht „spielen“, Szene, derselbe Versuch auf derselben Engine
    /// und dasselbe Fenster. Der **angezeigte** Zustand zählt hier nicht: Nach einer bestätigten Pause steht er auf
    /// `.paused`, und ausgerechnet dann fragt das Play der Übernahmephase. Anders als der
    /// **Beginn** eines neuen Archivwechsels (`allowsAudibleArchiveSwitch`), der den beobachteten Zustand verlangt.
    private func allowsAudibleArchiveStandby(windowEpoch: Int, attemptID: Int, engineID: ObjectIdentifier) -> Bool {
        guard takeoverWindowIsCurrent(epoch: windowEpoch),
              case .playing = phase, archivePlayback != nil, holdsOwnership, !isDisplaced,
              playbackAttemptID == attemptID, let engine,
              ObjectIdentifier(engine as AnyObject) == engineID else { return false }
        return playbackIntent == .playing && sceneActivity != .background && !intentState.isCovered
    }

    /// Gehört die Übernahme noch zur aktuellen Fenster-Epoche? Vor dem Einsetzen des Fensters (der Aufruf der Engine
    /// läuft synchron) gilt die vorgemerkte Epoche, danach die des Fensters.
    private func takeoverWindowIsCurrent(epoch: Int) -> Bool {
        if let window = archiveRuntime.seamless.window { return window.fromStandby && window.epoch == epoch }
        return standby.takeoverEpoch == epoch
    }

    /// B hat nach der Übernahme kein Bild (E2/E3) und ist gestoppt: genau ein Neuabruf desselben Abschnitts — nur, wenn
    /// Fenster-Epoche, Versuch und Engine noch die der Übernahme sind (K3). Ein veraltetes `declined` bewirkt nichts.
    private func archiveStandbyDeclined(windowEpoch: Int, attemptID: Int, engineID: ObjectIdentifier) {
        guard let window = archiveRuntime.seamless.window, window.fromStandby, window.epoch == windowEpoch,
              window.attemptID == attemptID, window.engineID == engineID, playbackAttemptID == attemptID,
              let archive = archivePlayback, archive.attemptID == attemptID else { return }
        invalidateArchiveSeamless()
        refetchArchive(archive, segment: window.segment, rest: 0, seekTarget: nil)
    }

    /// Nach einer Übernahme: Bis die Engine sie mit ihrem `.buffering` bestätigt, stammen Meldungen
    /// aus der Zeit davor (ein doppeltes Ende von A) und werden verworfen (`false`).
    func admitsAfterStandbySwitch(_ window: ArchiveSeamlessWindow, _ state: PlaybackState) -> Bool {
        guard window.awaitsSwitchAck else { return true }
        guard state == .buffering || state == .playing else { return false }
        archiveRuntime.seamless.window?.awaitsSwitchAck = false
        return true
    }

    /// Ende oder Fehler im umgeschalteten Fenster (Plan 11.4 Schritt 8). Ist B nach der Übernahme
    /// ohne Bild zu Ende gegangen, folgt einmal der Anschluss auf derselben Instanz mit demselben
    /// Abschnitt (K4b), dessen Fenster bei weiterem Scheitern wie gewohnt neu abruft (K4a). Sonst
    /// vorzeitiges Ende (K4a). - Returns: wie `closeArchiveSeamlessWindowAfterFailure`.
    func finishArchiveSeamlessWindow(after state: PlaybackState, _ window: ArchiveSeamlessWindow) -> Bool {
        guard window.fromStandby, state == .ended, let archive = archivePlayback else {
            return closeArchiveSeamlessWindowAfterFailure()
        }
        invalidateArchiveSeamless()
        continueAtNextArchiveSegment(archive, segment: window.segment)
        return false
    }

    // MARK: - Gemeinsame Bausteine

    /// Der Abschnitt als Medium für die Engine — gemeinsam für Anschluss und Vorausladen.
    func archiveSegmentMedia(url: URL, segment: ArchiveTimeline.Segment) -> MediaItem {
        MediaItem(
            id: currentItem.streamID, title: currentItem.title, url: url,
            streamType: EngineRouter().streamType(for: url), kind: currentItem.kind.mediaKind,
            archiveSegmentDuration: segment.duration
        )
    }

    /// Setzt den Abschnitt im laufenden Versuch um (Anschluss oder Übernahme): Anfang des neuen
    /// Abschnitts, eigene Uhr ohne Sprung, gemerkte Stelle verworfen.
    func adoptArchiveSegmentInPlace(_ archive: ArchivePlayback, segment: ArchiveTimeline.Segment, media: MediaItem) {
        var next = archive
        next.segment = segment
        next.generation += 1
        next.pendingStartOffset = nil
        next.lastSeekTarget = nil
        next.seekLanded = false
        next.clock = ArchivePlaceClock(anchorOffset: 0, anchoredAt: archiveNow(), awaitsLanding: false)
        archivePlayback = next
        // Die gemerkte Stelle gehört dem alten Abschnitt; im neuen zählt erst eine neue Probe.
        archiveRuntime.lastPlace = nil
        noteSeamlessArchiveMedia(media)
    }

    /// Entwertet eine offene Auflösung und verwirft ein geöffnetes B in der Engine — vor allem
    /// anderen, was der Aufrufer danach tut.
    func invalidateArchiveStandby() {
        standby.epoch += 1
        standby.resolveTask?.cancel()
        standby.resolveTask = nil
        guard standby.openEpoch != nil else { return }
        standby.openEpoch = nil
        standby.segment = nil
        standby.media = nil
        (engine as? any ArchiveStandbyCapable)?.discardArchiveStandby()
    }
}
