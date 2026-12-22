import Foundation
import IPTVModels
import IPTVPlayback

/// **Ausdrückliche Wiedergabeabsicht** (B-891 PR 3b, Plan 10.2/12.2). Ein Archiv-Übergang darf
/// nie Ton ausgeben, wenn die Nutzerin pausiert hat, die Jugendschutz-Abdeckung liegt oder die
/// App im Hintergrund ist. Der Engine-Zustand allein trägt das nicht: Ein bereits eingereihtes
/// Ende kommt vor dem `.paused` an, und VLC kann eine Pause vor dem Öffnen verlieren.
public enum PlaybackIntent: Sendable, Equatable {
    case playing
    case paused
}

/// Wiedergabeabsicht und was die Jugendschutz-Abdeckung (`PlayerScreen`) bei der Freigabe
/// wiederherstellt.
struct PlaybackIntentState {
    var intent: PlaybackIntent = .playing
    var isCovered = false
    /// Die Abdeckung hat die laufende Engine pausiert → bei der Freigabe weiterspielen.
    var coverPausedEngine = false
    /// Die Absicht vor der Abdeckung; die Abdeckung selbst setzt „pausiert" (12.2).
    var intentBeforeCover: PlaybackIntent = .playing
}

/// Stufe des Anschlussfensters.
enum ArchiveSeamlessStage: Equatable {
    /// Die alte Datei ist zu Ende, die neue Adresse wird aufgelöst.
    case resolving
    /// Die Engine spielt das neue Medium, ein Bild fehlt noch.
    case switched
}

/// **Anschluss im laufenden Versuch (B-891 PR 3b, Plan K4b, 9.4 mit 10.1–10.5, 12.2–12.4).**
///
/// Am natürlichen Dateiende wechselt dieselbe Engine das Medium (`continueSeamlessly(with:)`),
/// ohne neuen Versuch, ohne `.loading` und ohne Phasenwechsel. Ablauf:
/// 1. `.ended` des Abschnitts kommt abgefangen an (nie veröffentlicht), die Zeitrechnung bestätigt
///    das natürliche Ende und liefert den nächsten Abschnitt.
/// 2. Fenster öffnen (Stufe `resolving`), neue Generation, Adresse auflösen.
/// 3. Nach der Auflösung, im selben Hauptaktor-Schritt wie der Wechsel: Generation, Versuch,
///    Engine-Instanz, Archiv, Phase, Verdrängung, Absicht, Szene und Abdeckung prüfen.
/// 4. `continueSeamlessly` — `false` → Neuabruf (K4a). Stufe `switched`: `.buffering`/`.loading`
///    bleiben unveröffentlicht, `playbackState` bleibt `.playing`.
/// 5. Erst ein `.playing` MIT Bildnachweis des neuen Mediums schließt das Fenster (10.1).
/// 6. Wächter: 4 s ohne Bild → echten Zustand zeigen, 10 s → Neuabruf. Er ruht bei Pause.
///
/// **Was entwertet:** Jede Entwertung erhöht `epoch` — Sprung, Nutzeraktion in der Auflösung,
/// Abdeckung, Hintergrund, ein weiterer Anschluss, Ende des Archivzustands und Schließen
/// (`cancelArchiveWork`). Eine verspätete Auflösung, ein doppeltes Ende und ein verspäteter
/// Wächter prüfen die Generation und tun dann nichts.
extension PlayerSessionModel {
    struct ArchiveSeamlessWindow {
        let epoch: Int
        let attemptID: Int
        let engineID: ObjectIdentifier
        /// Der nächste Abschnitt — beginnt genau am Ende des vorigen.
        let segment: ArchiveTimeline.Segment
        var stage: ArchiveSeamlessStage
        /// Nach 4 s ohne Bild sieht die Oberfläche den echten Zustand (Plan 9.4 Schritt 9).
        var revealsRealState = false
        /// Das Fenster folgt einer Übernahme des vorausgeladenen Players (PR 3c).
        var fromStandby = false
        /// Bis die Engine die Übernahme mit ihrem `.buffering` bestätigt, stammen Meldungen aus der
        /// Zeit davor (etwa ein doppeltes Ende von A) und gehören keinem Abschnitt.
        var awaitsSwitchAck = false
        /// Der Wächter hat nach belegtem Bild bei angehaltener Engine geruht (Halt). Das
        /// Aufheben des Halts (Play) startet ihn frisch — auch bei unveränderter Absicht.
        var watchRestsOnHold = false
    }

    struct ArchiveSeamlessRuntime {
        var window: ArchiveSeamlessWindow?
        /// Die Anschlussgeneration (Plan 10.3). Zählt nur weiter, nie zurück.
        var epoch = 0
        var resolveTask: Task<Void, Never>?
        var watchTask: Task<Void, Never>?
        /// Vorausladen (PR 3c, `PlayerSessionModel+ArchiveStandby.swift`).
        var standby = ArchiveStandbyRuntime()
    }

    static let seamlessRevealDelay: Duration = .seconds(4)
    /// Nach dem Zeigen bis zum Neuabruf; zusammen 10 s.
    static let seamlessFallbackDelay: Duration = .seconds(6)

    // MARK: - Wiedergabeabsicht

    var playbackIntent: PlaybackIntent {
        get { intentState.intent }
        set { intentState.intent = newValue }
    }

    /// Ein frischer Versuch im Hintergrund startet pausiert (B-420) — Absicht vor der Mutation.
    /// Unter der Jugendschutz-Abdeckung (B-899) startet er ebenfalls pausiert: Die Abdeckung hat
    /// die Engine, die es beim Auflegen noch nicht gab, nie angehalten.
    func pauseNewEngineIfNotAudible(_ newEngine: any PlaybackEngine) {
        if sceneActivity == .background, !newEngine.allowsPiP {
            playbackIntent = .paused
            newEngine.pause()
            return
        }
        guard intentState.isCovered else { return }
        let startedPaused = playbackIntent == .paused
        // Im Archiv hat die Abdeckung die Vorabsicht schon gemerkt; ein frischer Live-/Film-Versuch
        // hat sie mit `.playing` überschrieben (`bindArchiveAttempt`).
        if archivePlayback == nil { intentState.intentBeforeCover = playbackIntent }
        playbackIntent = .paused
        if !startedPaused { newEngine.pause() }
        intentState.coverPausedEngine = true
    }

    /// `play()` einer Engine, die gerade erst geladen wurde (In-Place-Zap, Anbieter-Warten-Neuaufbau):
    /// Liegt die Abdeckung, hält die Engine sofort wieder an und die Freigabe spielt sie an.
    /// - Parameter adoptsIntent: Der Zap ist ein neuer Wunsch zu spielen → gilt nach der Freigabe.
    func playHoldingUnderCover(_ engine: any PlaybackEngine, adoptsIntent: Bool) {
        engine.play()
        guard intentState.isCovered else { return }
        if adoptsIntent {
            intentState.intentBeforeCover = playbackIntent
            playbackIntent = .paused
        }
        engine.pause()
        intentState.coverPausedEngine = true
    }

    /// Pause/Wiedergabe der Bedienung (Taste, Fernbedienung). Die Absicht steht VOR der Mutation
    /// fest: Ein im selben Moment eingereihtes Ende findet sie schon vor.
    public func togglePlayback() {
        // Unter der Abdeckung (B-899) darf auch die tvOS-Play/Pause-Taste nicht anspielen.
        guard let engine, !intentState.isCovered else { return }
        if playbackState == .playing {
            setPlaybackIntent(.paused)
            engine.pause()
        } else {
            setPlaybackIntent(.playing)
            engine.play()
        }
    }

    /// Jugendschutz-Abdeckung (`PlayerScreen`). Setzt die Absicht unabhängig vom Zustand auf
    /// „pausiert" (12.2). Pausiert wird eine spielende Engine wie bisher — zusätzlich eine
    /// öffnende oder puffernde (B-899, vorher nur im Archiv), gleich was die Oberfläche gerade
    /// zeigt (nach dem 4-s-Wächter steht dort `.buffering`, VLC kann trotzdem
    /// gleich Ton ausgeben). Die Engine hält eine Pause beim Laden bis zur Freigabe. Weitergespielt wird nur, wenn die Abdeckung selbst
    /// pausiert hat, vorher „spielen" gewünscht war und die App nicht im Hintergrund ist — ein zu
    /// Ende gespielter Titel startet so nie neu.
    public func applyParentalCover(_ covered: Bool) {
        guard covered != intentState.isCovered else { return }
        intentState.isCovered = covered
        if covered {
            // B-907 (A2): Die Abdeckung widerruft die Sendefreigabe sofort und räumt jedes Angebot; nach der
            // Freigabe startet der Abruf mit frischer Freigabe neu. Die Bindung samt Abbruchmarke bleibt.
            suspendSegmentWorkForCover()
            revokeTitleResumeOffer()
            intentState.intentBeforeCover = playbackIntent
            intentState.coverPausedEngine = false
            setPlaybackIntent(.paused)
            if let engine, playbackState == .playing || engineMayStartAudio(engine) {
                engine.pause()
                intentState.coverPausedEngine = true
            }
            return
        }
        let pausedEngine = intentState.coverPausedEngine
        intentState.coverPausedEngine = false
        resumeEpisodeSegmentsAfterCover()
        guard intentState.intentBeforeCover == .playing, sceneActivity != .background else { return }
        setPlaybackIntent(.playing)
        // Eine zu Ende gespielte oder gescheiterte Engine startet nicht neu (L5, B-899).
        if pausedEngine, let engine, engine.state.resumesAfterCover { engine.play() }
    }

    /// Eine Engine, die gleich (wieder) Ton ausgeben kann: lädt, puffert oder spielt — gleich ob
    /// Archiv, Live oder Film (B-899).
    private func engineMayStartAudio(_ engine: any PlaybackEngine) -> Bool {
        switch engine.state {
        case .loading, .buffering, .playing: return true
        case .idle, .paused, .ended, .failed: return false
        }
    }

    func setPlaybackIntent(_ intent: PlaybackIntent) {
        let changed = playbackIntent != intent
        playbackIntent = intent
        // PR 3c: Pause, Abdeckung und Hintergrund verwerfen B vor der Engine-Pause (Plan 11.5, 12.2).
        if intent == .paused { invalidateArchiveStandby() }
        archiveSeamlessIntentChanged(intentChanged: changed)
    }

    /// Darf ein Archiv-Übergang jetzt hörbar starten? Absicht, angezeigter Zustand, Szene und
    /// Abdeckung — an jeder Stelle, an der ein Übergang abspielen würde.
    var allowsAudibleArchiveSwitch: Bool {
        playbackIntent == .playing && playbackState != .paused
            && sceneActivity != .background && !intentState.isCovered
    }

    /// Startet ein Neuabruf (K4a) pausiert? Absicht oder angezeigte Pause genügt.
    var archiveTransitionStartsPaused: Bool {
        playbackIntent == .paused || playbackState == .paused
    }

    // MARK: - Anschluss beginnen

    /// Natürliches Ende mit nächstem Abschnitt: zuerst der vorausgeladene Player (PR 3c), dann der
    /// Anschluss auf derselben Engine, wenn er hörbar starten darf und die Engine es kann; sonst
    /// Neuabruf (K4a), der die Pause übernimmt. Jeder Rückfall verwirft B zuerst.
    func continueAtNextArchiveSegment(_ archive: ArchivePlayback, segment: ArchiveTimeline.Segment) {
        guard allowsAudibleArchiveSwitch, archiveRuntime.seamless.window == nil,
              let engine, let source, archive.attemptID == playbackAttemptID else {
            refetchArchive(archive, segment: segment, rest: 0, seekTarget: nil)
            return
        }
        // E1: Hat A nie ein Bild gezeigt, gibt es keinen nahtlosen Wechsel — der Titel startet sofort auf dem normalen
        // Weg (kurze Lücke statt zehn Sekunden Warten, Nutzerentscheid 2).
        if let capable = engine as? any ArchiveStandbyCapable, !capable.mediumShowedPicture {
            invalidateArchiveSeamless()
            refetchArchive(archive, segment: segment, rest: 0, seekTarget: nil)
            return
        }
        if takeOverArchiveStandbyIfReady(archive, engine: engine) { return }
        invalidateArchiveSeamless()
        let epoch = archiveRuntime.seamless.epoch
        archiveRuntime.seamless.window = ArchiveSeamlessWindow(
            epoch: epoch, attemptID: playbackAttemptID, engineID: ObjectIdentifier(engine as AnyObject),
            segment: segment, stage: .resolving
        )
        let item = currentItem
        let resolve = attachedDependencies.archive.resolveURL
        let timeZone = archive.serverTimeZone
        archiveRuntime.seamless.resolveTask = Task { [weak self] in
            let url = try? await resolve(item, source, segment.start, segment.minutes, timeZone)
            self?.completeArchiveSeamlessResolve(epoch: epoch, url: url)
        }
    }

    /// Schritt 3–5: alles prüfen und ohne Wartepunkt umschalten.
    private func completeArchiveSeamlessResolve(epoch: Int, url: URL?) {
        // Verspätet oder entwertet: Wer entwertet hat, hat den Fortgang schon übernommen.
        guard var window = archiveRuntime.seamless.window, window.epoch == epoch,
              window.stage == .resolving else { return }
        archiveRuntime.seamless.resolveTask = nil
        guard let archive = archivePlayback, !isDisplaced, case .playing = phase,
              window.attemptID == playbackAttemptID, archive.attemptID == playbackAttemptID,
              let engine, ObjectIdentifier(engine as AnyObject) == window.engineID else {
            // Ohne gültigen Versuch gibt es nichts fortzusetzen (der Abbau läuft schon).
            invalidateArchiveSeamless()
            return
        }
        guard let url, allowsAudibleArchiveSwitch else {
            // Auflösung gescheitert oder kein hörbarer Start erlaubt: Neuabruf; er meldet einen
            // Auflösungsfehler selbst und startet bei Pause pausiert.
            fallBackToArchiveRefetch(archive, segment: window.segment)
            return
        }
        let media = archiveSegmentMedia(url: url, segment: window.segment)
        guard engine.continueSeamlessly(with: media) else {
            fallBackToArchiveRefetch(archive, segment: window.segment)
            return
        }
        adoptArchiveSegmentInPlace(archive, segment: window.segment, media: media)
        window.stage = .switched
        archiveRuntime.seamless.window = window
        armArchiveSeamlessWatch()
    }

    private func fallBackToArchiveRefetch(_ archive: ArchivePlayback, segment: ArchiveTimeline.Segment) {
        invalidateArchiveSeamless()
        refetchArchive(archive, segment: segment, rest: 0, seekTarget: nil)
    }

    // MARK: - Zustände im Fenster

    /// Leitet einen Zustand der aktuellen Engine durchs Fenster.
    /// - Returns: `nil` = normal weiter; sonst die Antwort von `interceptArchiveTermination`
    ///   (`false` = nicht veröffentlichen, `true` = Beobachtung mit Fehler beenden).
    func routeStateThroughArchiveSeamlessWindow(_ state: PlaybackState) -> Bool? {
        guard let window = archiveRuntime.seamless.window else { return nil }
        // Die alte Datei ist zu Ende: Weitere Meldungen der Engine (ein doppeltes Ende, ein
        // Nachzügler) gehören keinem Abschnitt.
        guard window.stage == .switched, admitsAfterStandbySwitch(window, state) else { return false }
        switch state {
        case .buffering, .loading, .idle:
            // B-603: kein Lade-/Pufferzustand an die Oberfläche, solange der Wächter schweigt.
            guard window.revealsRealState else { return false }
            publishPlaybackState(state)
            return false
        case .playing:
            // E3: Kommt `.playing` ohne Bild und nach Befund der Spurlage ohne Videospur, gibt es kein Bild zu
            // erwarten: sofort neu abrufen statt auf den Wächter zu warten. Bei `unknown` gilt der Wächter (K5).
            if let capable = engine as? any ArchiveStandbyCapable, capable.pictureExpectation == .absent,
               !(engine?.hasDisplayedPictureOfCurrentMedia ?? false), let archive = archivePlayback {
                fallBackToArchiveRefetch(archive, segment: window.segment)
                return false
            }
            guard let engine, engine.hasDisplayedPictureOfCurrentMedia else { return false }
            closeArchiveSeamlessWindow()
            return nil
        case .paused:
            return nil
        case .ended, .failed:
            return finishArchiveSeamlessWindow(after: state, window)
        }
    }

    /// Fehler oder Ende im Fenster: vorzeitiges Ende im neuen Abschnitt (Neuabruf an der Stelle,
    /// ohne Bild also an dessen Anfang; zweimal ohne Fortschritt → Fehler).
    /// - Returns: `true` bei Fehler (keine Schleife); den Abbau der Engine übernimmt der Aufrufer.
    func closeArchiveSeamlessWindowAfterFailure() -> Bool {
        invalidateArchiveSeamless()
        return continueArchiveAfterEnd()
    }

    private func closeArchiveSeamlessWindow() {
        invalidateArchiveSeamless()
    }

    /// Ein Sprung im Fenster: Die Datei gehört der Engine noch nicht sicher (auflösend ist sie
    /// sogar zu Ende) — also Neuabruf am Ziel, an der Live-Kante zurück zu Live.
    func refetchArchiveSeamlessWindow(at target: Date) {
        guard var archive = archivePlayback else { return }
        invalidateArchiveSeamless()
        let now = archiveNow()
        guard case let .refetch(segmentStart, rest) = ArchiveTimeline.classify(target: target, in: nil, now: now),
              case let .segment(segment) = ArchiveTimeline.segment(
                from: segmentStart, reference: now, programmeEnd: archive.programme.end
              ) else {
            returnToLive()
            return
        }
        archive.history.reset()
        refetchArchive(archive, segment: segment, rest: rest, seekTarget: target)
    }

    // MARK: - Wächter und Entwertung

    /// Absicht geändert: Auflösend gilt ein nicht mehr hörbarer Start sofort als Neuabruf mit
    /// Pause (die Auflösung ist damit entwertet); umgeschaltet ruht der Wächter während der Pause
    /// und beginnt beim Weiterspielen neu.
    /// - Parameter intentChanged: Nur ein **tatsächlicher** Absichtswechsel startet den Wächter neu. Ein wiederholtes Play
    ///   bei gleicher Absicht lässt ihn weiterlaufen — sonst verschöbe jeder Tastendruck die Frist für einen bildlosen
    ///   Abschnitt. Nach einer echten Pause beginnt die Frist frisch.
    private func archiveSeamlessIntentChanged(intentChanged: Bool) {
        guard let window = archiveRuntime.seamless.window, let archive = archivePlayback else { return }
        switch window.stage {
        case .resolving:
            guard !allowsAudibleArchiveSwitch else { return }
            fallBackToArchiveRefetch(archive, segment: window.segment)
        case .switched:
            if playbackIntent == .paused {
                archiveRuntime.seamless.watchTask?.cancel()
                archiveRuntime.seamless.watchTask = nil
            } else if intentChanged || window.watchRestsOnHold {
                // Nur ein echter Absichtswechsel oder das Ende eines Halts: Wiederholtes Play bei laufender Frist
                // verschiebt sie nicht (R5-P2).
                armArchiveSeamlessWatch()
            }
        }
    }

    /// 4 s ohne Bild → echten Zustand zeigen; weitere 6 s → Neuabruf (K4a). Über die Schlaf-Naht.
    func armArchiveSeamlessWatch() {
        archiveRuntime.seamless.watchTask?.cancel()
        guard let window = archiveRuntime.seamless.window, playbackIntent == .playing else { return }
        let epoch = window.epoch
        archiveRuntime.seamless.window?.watchRestsOnHold = false
        let sleep = attachedDependencies.sleep
        archiveRuntime.seamless.watchTask = Task { [weak self] in
            do { try await sleep(Self.seamlessRevealDelay) } catch { return }
            guard !Task.isCancelled, let self, self.archiveSeamlessWatchIsCurrent(epoch) else { return }
            self.archiveRuntime.seamless.window?.revealsRealState = true
            if let state = self.engine?.state { self.publishPlaybackState(state) }
            do { try await sleep(Self.seamlessFallbackDelay) } catch { return }
            guard !Task.isCancelled, self.archiveSeamlessWatchIsCurrent(epoch) else { return }
            // Der 4/10-s-Rückfall gilt bildlosen Abschnitten. Hat B sein Bild belegt und hält
            // das Gate `.playing` bis zum ausdrücklichen Play zurück (Selbstanhalten), bleibt das Fenster — mit ihm die
            // Bindung der Tonzustimmung, die das spätere Play braucht. Das Fenster schließt `.playing` mit Bild.
            if self.archiveSeamlessPictureIsProvenAndHeld {
                self.archiveRuntime.seamless.window?.watchRestsOnHold = true
                return
            }
            // Kein Fehler-Ausgang der Beobachtung baut hier ab: Endet es in der Fehleransicht,
            // schließt der Wächter die hängende Verbindung selbst (wie der Live-Startwächter).
            if self.closeArchiveSeamlessWindowAfterFailure() { self.engine?.teardown() }
        }
    }

    /// Das Bild des aktuellen Mediums ist belegt (`hasDisplayedPictureOfCurrentMedia`, an das eigene Medienobjekt
    /// gebunden — dasselbe Signal, das `.playing` im Fenster schließt), und die Engine steht angehalten (`.paused`).
    private var archiveSeamlessPictureIsProvenAndHeld: Bool {
        guard let engine else { return false }
        return engine.hasDisplayedPictureOfCurrentMedia && engine.state == .paused
    }

    private func archiveSeamlessWatchIsCurrent(_ epoch: Int) -> Bool {
        guard let window = archiveRuntime.seamless.window else { return false }
        return window.epoch == epoch && window.stage == .switched && playbackIntent == .playing
    }

    /// Entwertet Fenster, Auflösung und Wächter (neue Generation) und ein vorausgeladenes B.
    func invalidateArchiveSeamless() {
        invalidateArchiveStandby()
        archiveRuntime.seamless.epoch += 1
        archiveRuntime.seamless.window = nil
        archiveRuntime.seamless.resolveTask?.cancel()
        archiveRuntime.seamless.resolveTask = nil
        archiveRuntime.seamless.watchTask?.cancel()
        archiveRuntime.seamless.watchTask = nil
    }
}

private extension PlaybackState {
    /// Nach der Abdeckung wieder anspielen? Nicht bei Ende, Fehler oder Leerlauf.
    var resumesAfterCover: Bool {
        switch self {
        case .loading, .buffering, .playing, .paused: true
        case .idle, .ended, .failed: false
        }
    }
}
