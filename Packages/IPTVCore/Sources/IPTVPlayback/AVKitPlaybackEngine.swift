import AVFoundation
import CoreMedia
import Foundation
import IPTVModels
import os

/// Zustand eines einzelnen programmatischen Sprungs (`seek(to:)`), gebunden an Medium und Auftragsnummer.
struct AVKitProgrammaticSeek: Equatable {
    enum Phase: Equatable {
        /// `AVPlayer.seek(to:completionHandler:)` läuft; noch keine `timeJumped`-Meldung gesehen.
        case inFlight
        /// Erste `timeJumped`-Meldung während des laufenden Auftrags; Zuordnung erst nach `finished == true`
        /// und Abgleich mit der echten Landeposition belastbar.
        case pendingVerification(jumpSeconds: TimeInterval)
        /// `finished == true` vor der zugehörigen `timeJumped`-Meldung; genau ein Nachzügler an `landedSeconds`
        /// (≤ 0,5 s) gehört noch zu diesem Sprung.
        case awaitingLandingJump(landedSeconds: TimeInterval)
    }

    let id: Int
    let itemID: ObjectIdentifier
    var phase: Phase
}

/// `PlaybackEngine`-Implementierung über `AVPlayer` — für HLS-Streams (siehe `EngineRouter`).
/// Beobachtet den Player-/Item-Zustand klassisch per KVO (`observe(_:changeHandler:)`) und
/// `NotificationCenter` statt Combine (Hard Rule) und spiegelt Änderungen in einen
/// `AsyncStream<PlaybackState>`. Alle KVO-/Notification-Callbacks laufen auf beliebigen Threads —
/// jede State-Mutation hüpft deshalb explizit über `Task { @MainActor in … }` zurück auf den Aktor.
@MainActor
public final class AVKitPlaybackEngine: PlaybackEngine {
    public let player = AVPlayer()

    public private(set) var state: PlaybackState = .idle {
        didSet { continuation.yield(state) }
    }

    public var statePublisher: AsyncStream<PlaybackState> { stream }

    /// Dünner Kleber über `player.currentTime()`/`currentItem.duration` — ohne abspielendes
    /// Medium nicht deterministisch testbar (analog zu `mapState`, das die pure Logik separat
    /// hält). `duration` ist `indefinite`/NaN bei Live bzw. bevor die Metadaten geladen sind.
    public var playbackTime: PlaybackTime? {
        guard let item = player.currentItem else { return nil }
        let position = player.currentTime().seconds
        let itemDuration = item.duration
        let duration: TimeInterval? = itemDuration.isNumeric ? itemDuration.seconds : nil
        return PlaybackTime.sanitized(position: position, duration: duration)
    }

    public let allowsPiP = true

    public let engineKind: EngineRouter.EngineKind = .avkit

    /// B-908 P5e: meldet manuelles Spulen über die native AVKit-Transportleiste (ohne programmatische `seek`-Aufrufe).
    public var onExternalUserSeek: (@MainActor () -> Void)?

    private let stream: AsyncStream<PlaybackState>
    private let continuation: AsyncStream<PlaybackState>.Continuation

    private var timeControlObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var timeJumpedObserver: NSObjectProtocol?
    private var nextProgrammaticSeekID = 0
    private var activeProgrammaticSeek: AVKitProgrammaticSeek?

    public init() {
        let (stream, continuation) = AsyncStream.makeStream(of: PlaybackState.self)
        self.stream = stream
        self.continuation = continuation
        continuation.yield(.idle)
    }

    public func load(_ media: MediaItem) {
        PlaybackAudioSession.activate()
        teardownObservers()
        // Kanal-Zapping startet neutral: Bildformat-Wahl gilt pro Wiedergabe (B-461, Muster wie
        // zuvor schon im VLC-Pfad).
        videoGravity = .fit
        let item = AVPlayerItem(url: media.url)
        player.replaceCurrentItem(with: item)
        state = .loading
        observe(item: item)
    }

    public func play() {
        // Explizite Wiedergabe nach dem Ende ist ein Replay (B-604): Die
        // Terminalregel von `.ended` gilt NACHZÜGLERN, nicht der Nutzerabsicht. Ohne diesen Zweig
        // bliebe der Zustand hängen — und AVPlayer stünde ohnehin am Medienende, ein nacktes
        // `play()` wäre ein stiller No-op. Der Sprung an den Anfang macht daraus ein echtes
        // Neu-Abspielen; die KVO-Kette meldet den Fortgang wieder, sobald `.ended` verlassen ist.
        if state == .ended {
            performProgrammaticSeek(to: 0)
            state = .loading
        }
        player.play()
    }

    public func pause() {
        player.pause()
    }

    /// Seek ist bei VOD sinnvoll (siehe Design); bei Live-Streams ruft die UI diese Methode nicht auf.
    public func seek(to seconds: TimeInterval) {
        performProgrammaticSeek(to: seconds)
    }

    /// Track-UI ist Backlog (Protokoll kann es, UI nicht) — bewusster No-Op vorerst.
    public func setAudioTrack(_ id: AudioTrackID) {}

    /// Track-UI ist Backlog (Protokoll kann es, UI nicht) — bewusster No-Op vorerst.
    public func setSubtitleTrack(_ id: SubtitleTrackID?) {}

    // MARK: - Bildformat (B-461)

    /// Nur Zustands-Ablage: `AVPlayer` selbst kennt keine Gravity (die sitzt auf
    /// `AVPlayerLayer`/`AVPlayerViewController`) — die App-Schicht
    /// (`AVPlayerViewControllerRepresentable`) liest diesen Wert und wendet ihn auf den
    /// tatsächlich sichtbaren Controller an.
    public private(set) var videoGravity: VideoGravity = .fit

    public func setVideoGravity(_ gravity: VideoGravity) {
        videoGravity = gravity
    }

    public func teardown() {
        teardownObservers()
        player.replaceCurrentItem(with: nil)
        state = .idle
        continuation.finish()
    }

    private func observe(item: AVPlayerItem) {
        // B-211: Callbacks feuern auf beliebigen Threads, der MainActor-Hop landet asynchron —
        // bei Engine-Wiederverwendung (In-Place-Zapping) kann ein VOR einem neuen `load()`
        // geschedulter Hop DANACH eintreffen und den Zustand des neuen Items überschreiben.
        // Deshalb validiert jeder Hop im Moment der Verarbeitung: der timeControl-Hop liest den
        // Player-Zustand frisch (statt den Callback-Schnappschuss zu übernehmen), Item-gebundene
        // Hops prüfen per Identität, ob ihr Item noch das aktuelle ist — veraltete Meldungen
        // werden verworfen. Nicht deterministisch unit-testbar (KVO lässt sich ohne echten
        // abspielenden Player nicht synthetisch feuern); `mapState` bleibt separat getestet.
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                // Auch hier an die Item-Identität binden (nicht nur frisch lesen): ein Hop der
                // ALTEN Beobachtungs-Generation, der nach einem load()-Wechsel läuft, würde sonst
                // den frisch gesetzten .loading-Zustand mit dem Momentan-Status überschreiben
                // (z.B. .paused, bevor play() lief). Die neue Generation liefert ihre Events selbst.
                guard let self, let item, self.player.currentItem === item else { return }
                // `.ended` ist terminal gegenüber NACHZÜGLERN (B-604): AVPlayer pausiert am
                // Medienende intern, und die Reihenfolge der beiden MainActor-Hops (End-Notification
                // vs. dieser KVO-Hop) ist nicht garantiert — ohne diesen Guard könnte ein
                // nachlaufendes `.paused` das Ende überschreiben und Autoplay bliebe stumm.
                //
                // Eine echte WIEDERAUFNAHME muss aber durchkommen: Der
                // „Erneut abspielen"-Knopf der AVKit-Systemsteuerung greift direkt auf den
                // `AVPlayer` zu und läuft nicht durch `play()`. Blockte dieser Guard auch das,
                // bliebe der Zustand auf `.ended` stehen, obwohl die Folge wieder läuft — der
                // Fortschritts-Ticker startete nie und der Abschluss-Marker bliebe fälschlich
                // stehen. Die Unterscheidung ist scharf: Ein Nachzügler ist immer ein Nicht-Spielen,
                // eine Wiederaufnahme ist immer `timeControlStatus == .playing`.
                if self.state == .ended, self.player.timeControlStatus != .playing { return }
                // **Ein Fehlschlag wird hier mit Grund gemeldet oder gar nicht** (B-661).
                // Der erste Versuch prüfte stattdessen, ob schon ein Fehler
                // gemeldet WURDE — das trägt nur, wenn der Status-Hop zuerst lief. Läuft dieser
                // Hop zuerst, war der Zustand noch nicht `.failed`, der Riegel griff nicht, und
                // die nichtssagende Ersatzmeldung ging hinaus. Danach kommt nichts mehr an:
                // `observePlayback` verlässt den Zustandsstrom beim ersten Fehlschlag, der echte
                // Grund Sekundenbruchteile später erreicht die Ansicht also nie.
                //
                // Jetzt hängt nichts mehr an der Reihenfolge, weil beide Wege denselben Text
                // erzeugen — und `mapState` kann gar keinen Fehlerzustand mehr liefern.
                if let current = self.player.currentItem, current.status == .failed {
                    self.reportFailure(
                        detail: Self.failureDetail(for: current.error),
                        token: Self.logToken(for: current.error)
                    )
                    return
                }
                self.state = Self.mapState(timeControlStatus: self.player.timeControlStatus)
            }
        }
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self, weak item] observedItem, _ in
            guard observedItem.status == .failed else { return }
            // Text und Kennung hier bilden (der Fehler selbst ist nicht `Sendable`), protokolliert
            // wird aber erst nach der Identitätsprüfung: Beim Senderwechsel an
            // Ort und Stelle kann ein Rückruf des ALTEN Items noch unterwegs sein, während `load()`
            // längst ein neues gesetzt hat. Eine Zeile darüber verunreinigte genau die Diagnose,
            // für die dieser Zweig gebaut wurde.
            let detail = Self.failureDetail(for: observedItem.error)
            let trail = Self.logToken(for: observedItem.error)
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item else { return }
                self.reportFailure(detail: detail, token: trail)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item else { return }
                // Explizites Ende statt `.idle` (B-604) — `.idle` wäre vom Initial- und
                // Teardown-Zustand nicht unterscheidbar (Begründung am Enum-Fall).
                self.state = .ended
            }
        }
        timeJumpedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemTimeJumped,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                self.handleTimeJumped(for: item, currentSeconds: self.player.currentTime().seconds)
            }
        }
    }

    private func teardownObservers() {
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        if let timeJumpedObserver {
            NotificationCenter.default.removeObserver(timeJumpedObserver)
        }
        timeJumpedObserver = nil
        activeProgrammaticSeek = nil
    }

    /// **Der einzige Weg zu `.failed`** — Anzeige und Protokoll in einem, genau einmal je
    /// Ladevorgang (B-661).
    ///
    /// Beide Beobachter können einen Fehlschlag zuerst bemerken, und welcher gewinnt, ist nicht
    /// zugesagt. Lag die Protokollzeile nur im einen Zweig, fehlte sie immer dann, wenn der andere
    /// vorn lag — ausgerechnet bei den Fehlschlägen, für die sie gebaut wurde. Jetzt melden beide
    /// hierher, und der Zustand selbst entprellt: Steht bereits ein Fehlschlag, ist nichts zu tun.
    /// Das ist keine Wiederholung des früheren Riegels, denn beide Wege liefern denselben Text —
    /// es kann nicht mehr die schlechtere Meldung gewinnen.
    ///
    /// `load()` setzt den Zustand auf `.loading` zurück; die Entprellung gilt also je Titel.
    private func reportFailure(detail: String, token: String) {
        if case .failed = state { return }
        Self.logFailure(token)
        state = .failed(.loadFailed(detail))
    }

    /// Der sichtbare Grund eines gescheiterten Items — **die Stelle, die den Fehler nicht mehr
    /// wegwirft** (B-661).
    ///
    /// Bis hierher trug die Engine den echten AVFoundation-Text zwar in `loadFailed`, die
    /// Fehleransicht ersetzte ihn aber durch einen festen Satz. Jeder Fehlschlag sah damit gleich
    /// aus — ob nicht unterstütztes Format, verweigerter Zugriff oder abgerissene Verbindung. Genau
    /// das hat die Ursachensuche zu B-661 tagelang blind gemacht.
    ///
    /// Zwei Zeilen: ein Satz für den Menschen, darunter Bereich und Zahlencode für die Diagnose.
    /// Der Code ist bewusst **unübersetzt** — er ist eine Kennung, keine Sprache.
    ///
    /// **ADR 0002:** Aus dem Fehler wird ausschließlich gelesen, was keine Adresse enthalten kann —
    /// `domain` und `code`, beim verschachtelten Fehler ebenfalls nur diese beiden. `userInfo` wird
    /// nie ausgegeben; dort steht unter `NSURLErrorFailingURLErrorKey` die vollständige Adresse
    /// samt Zugangsdaten. Auch Apples `localizedDescription` bleibt außen vor:
    /// Sie ist Fremdtext, den das Betriebssystem frei zusammensetzt, und kann die scheiternde
    /// Adresse enthalten. Der Satz stammt deshalb aus einer **Positivliste** bekannter Kennungen —
    /// was dort nicht steht, bekommt den neutralen Satz und wird allein über den Code erkannt.
    nonisolated static func failureDetail(for error: (any Error)?) -> String {
        guard let error else { return String(localized: "Unbekannter Wiedergabefehler") }
        return UserFacingErrorText.message(
            for: error,
            fallback: String(localized: "Die Wiedergabe ist fehlgeschlagen."),
            extraReason: knownPlaybackReason
        )
    }

    /// Die Positivliste dieses Pfades. Die netzwerkweiten Kennungen stehen seit B-667 gemeinsam in
    /// `UserFacingErrorText` — hier bleibt nur, was ausschließlich beim Abspielen vorkommt.
    nonisolated static func knownReason(domain: String, code: Int) -> String? {
        UserFacingErrorText.knownReason(domain: domain, code: code)
            ?? knownPlaybackReason(domain, code)
    }

    /// Wiedergabe-eigene Kennungen. Der Fall aus B-661 (Anbieter antwortet mit 401) ist bewusst
    /// **nicht** hier, sondern in der gemeinsamen Liste: Er trifft jeden Ladeweg, nicht nur diesen.
    nonisolated private static func knownPlaybackReason(_ domain: String, _ code: Int) -> String? {
        switch (domain, code) {
        case (AVFoundationErrorDomain, AVError.Code.fileFormatNotRecognized.rawValue):
            return String(localized: "Dieses Format kann nicht abgespielt werden.")
        default:
            return nil
        }
    }

    /// Die Kennung eines Fehlers als Protokolltext — `nil`-fest und `Sendable`, damit der Aufrufer
    /// sie über den Aktorwechsel tragen kann (der Fehler selbst ist es nicht).
    nonisolated static func logToken(for error: (any Error)?) -> String {
        guard let error else { return "unknown" }
        return UserFacingErrorText.codeTrail(of: error as NSError)
    }

    /// Dieselbe Kennung ins Protokoll — **ohne** jeden Freitext.
    ///
    /// Der Unterschied zur Anzeige ist Absicht: Auf dem Bildschirm hilft ein Satz, im Protokoll
    /// zählt allein die Kennung, und alles Freitextige ist dort das Risiko, das ADR 0002 meint.
    nonisolated private static func logFailure(_ token: String) {
        failureLogger.error("playback-avkit failure=\(token, privacy: .public)")
    }

    nonisolated private static let failureLogger = Log.failure

    /// Reine Zustands-Abbildung — der einzige Teil dieser Engine, der ohne echten Player/Simulator
    /// testbar ist (siehe `AVKitPlaybackEngineTests`).
    ///
    /// **Kennt bewusst keinen Fehlerzustand mehr** (B-661): Diese Funktion sieht
    /// nur den Abspielstatus und weiß nichts über den Grund eines Fehlschlags. Sie lieferte dafür
    /// eine Ersatzmeldung — und genau die überholte in der Praxis die echte. Jetzt gibt es im
    /// gesamten Typ nur noch einen Weg zu `.failed`, und der trägt immer den Grund mit
    /// (`failureDetail(for:)`). Der Fehlerfall ist damit nicht durch einen Riegel entschärft,
    /// sondern aus dieser Funktion verschwunden.
    nonisolated static func mapState(timeControlStatus: AVPlayer.TimeControlStatus) -> PlaybackState {
        switch timeControlStatus {
        case .paused: return .paused
        case .waitingToPlayAtSpecifiedRate: return .buffering
        case .playing: return .playing
        @unknown default: return .idle
        }
    }
}

// MARK: - Programmatische Sprünge vs. natives Spulen (B-908 P5e)

extension AVKitPlaybackEngine {
    /// `true`, solange während eines laufenden programmatischen Sprungs eine erste Zeitsprung-Meldung eingetroffen
    /// ist, deren Herkunft erst durch den noch ausstehenden `AVPlayer.seek`-Abschluss geklärt wird.
    /// Solange dieser Zustand anhält, darf ein Film-Fortsetzangebot nicht angenommen werden.
    public var hasUnverifiedTimeJump: Bool {
        guard let active = activeProgrammaticSeek,
              let currentItem = player.currentItem,
              active.itemID == ObjectIdentifier(currentItem),
              case .pendingVerification = active.phase
        else { return false }
        return true
    }

    func performProgrammaticSeek(to seconds: TimeInterval) {
        let targetTime = CMTime(seconds: seconds, preferredTimescale: 600)
        guard let item = player.currentItem else {
            player.seek(to: targetTime)
            return
        }
        let seekID = beginProgrammaticSeek(for: item)
        player.seek(to: targetTime) { [weak self, weak item] finished in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.completeProgrammaticSeek(id: seekID, item: item, finished: finished)
                }
            } else {
                Task { @MainActor [weak self, weak item] in
                    self?.completeProgrammaticSeek(id: seekID, item: item, finished: finished)
                }
            }
        }
    }

    /// Registriert einen programmatischen Sprung für genau dieses Medium und liefert seine eindeutige Auftragsnummer.
    @discardableResult
    func beginProgrammaticSeek(for item: AVPlayerItem) -> Int {
        nextProgrammaticSeekID += 1
        let seekID = nextProgrammaticSeekID
        activeProgrammaticSeek = AVKitProgrammaticSeek(
            id: seekID, itemID: ObjectIdentifier(item), phase: .inFlight
        )
        return seekID
    }

    /// Verarbeitet den Abschluss eines programmatischen Sprungs, streng gebunden an Medium und Auftragsnummer:
    /// - Ein veralteter Abschluss nach Medienwechsel oder neuerem programmatischem Sprung bleibt wirkungslos.
    /// - `finished == false` heißt Unterbrechung (z. B. natives Spulen während des Startsprungs): meldet sofort
    ///   `onExternalUserSeek`.
    /// - `finished == true` prüft bei bereits eingetroffener Zeitsprung-Meldung die Landeposition (≤ 0,5 s) und
    ///   meldet bei Abweichung `onExternalUserSeek`; ansonsten wartet es auf genau einen Lande-Nachzügler.
    func completeProgrammaticSeek(
        id: Int, item: AVPlayerItem?, finished: Bool, landedSeconds: TimeInterval? = nil
    ) {
        guard let item, player.currentItem === item,
              var active = activeProgrammaticSeek,
              active.id == id, active.itemID == ObjectIdentifier(item)
        else { return }
        if !finished {
            activeProgrammaticSeek = nil
            onExternalUserSeek?()
            return
        }
        let landed = landedSeconds ?? player.currentTime().seconds
        switch active.phase {
        case .inFlight:
            active.phase = .awaitingLandingJump(landedSeconds: landed)
            activeProgrammaticSeek = active
        case .pendingVerification(let jumpSeconds):
            activeProgrammaticSeek = nil
            let matchesLanding = jumpSeconds.isFinite && landed.isFinite
                && abs(jumpSeconds - landed) <= 0.5
            if !matchesLanding {
                onExternalUserSeek?()
            }
        case .awaitingLandingJump:
            activeProgrammaticSeek = nil
        }
    }

    /// Bewertet einen `AVPlayerItemTimeJumped`-Sprung für das aktuelle Medium:
    /// - Während `.inFlight` wechselt die erste Meldung in `.pendingVerification(jumpSeconds:)` und sperrt damit
    ///   sofort die Angebotsannahme, bis `completeProgrammaticSeek` die Zuordnung bestätigt oder verwirft.
    /// - Eine zweite Meldung während desselben Flugs oder eine Meldung abseits der bestätigten Landeposition
    ///   (> 0,5 s) meldet sofort `onExternalUserSeek`.
    func handleTimeJumped(for item: AVPlayerItem, currentSeconds: TimeInterval) {
        let itemID = ObjectIdentifier(item)
        if var active = activeProgrammaticSeek, active.itemID == itemID {
            switch active.phase {
            case .inFlight:
                active.phase = .pendingVerification(jumpSeconds: currentSeconds)
                activeProgrammaticSeek = active
                return
            case .pendingVerification:
                // Zweiter Zeitsprung während desselben Flugs (z. B. sofortiges manuelles Spulen): nicht unterdrücken.
                activeProgrammaticSeek = nil
                onExternalUserSeek?()
                return
            case .awaitingLandingJump(let landed):
                activeProgrammaticSeek = nil
                if currentSeconds.isFinite, landed.isFinite, abs(currentSeconds - landed) <= 0.5 {
                    return
                }
            }
        }
        onExternalUserSeek?()
    }
}
