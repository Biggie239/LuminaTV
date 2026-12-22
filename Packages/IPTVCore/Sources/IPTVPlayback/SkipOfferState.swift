import Foundation
import IPTVModels

/// Was der Player gerade anbieten soll (B-907).
public enum SkipOffer: Sendable, Equatable {
    case none
    /// Knopf „Überspringen“; `target` ist die Sprungposition in Sekunden.
    case skip(kind: SkipSegmentKind, target: TimeInterval)
    /// Knopf „Nächste Folge“ im Abspann. `countdown` = die Zählung läuft: Sie startet höchstens
    /// einmal je Folge und bleibt `true`, solange der Abspann angeboten wird und der Nutzer nicht
    /// abgebrochen hat (Zustand, kein Impuls — die Sitzung schreibt nur Wertänderungen). Pausiert
    /// die Wiedergabe, bleibt sie `true`; das Anhalten der Restsekunden ist Sache des Knopfs.
    /// `postCreditsScene` = hinter dem Abspann folgt vermutlich noch eine Szene.
    case nextEpisode(countdown: Bool, postCreditsScene: Bool)
}

/// Eingabe je Takt (die Sitzung liefert sie mit ~1 Hz).
public struct SkipOfferInput: Sendable, Equatable {
    public var position: TimeInterval
    public var duration: TimeInterval?
    public var isPlaying: Bool
    public var hasNextEpisode: Bool
    public var autoplayEnabled: Bool
    /// Die Engine wartet noch auf die Landung eines Sprungs (`seek`).
    public var isAwaitingSeekLanding: Bool

    public init(
        position: TimeInterval,
        duration: TimeInterval?,
        isPlaying: Bool,
        hasNextEpisode: Bool,
        autoplayEnabled: Bool,
        isAwaitingSeekLanding: Bool = false
    ) {
        self.position = position
        self.duration = duration
        self.isPlaying = isPlaying
        self.hasNextEpisode = hasNextEpisode
        self.autoplayEnabled = autoplayEnabled
        self.isAwaitingSeekLanding = isAwaitingSeekLanding
    }
}

/// Reiner Wert-Automat für „Überspringen“ und „Nächste Folge“ im Abspann — ohne Uhr, wie
/// `AutoplayCountdownState`. Die Sitzung ruft `evaluate` je Takt und `didSkip`/`didCancelCountdown`
/// bei Nutzeraktionen. Eine Instanz gilt für EINE Folge und einen Versuch.
///
/// Bestätigte Position: Solange `isAwaitingSeekLanding` gilt, kann die Engine schon das Sprungziel
/// melden, ohne dort zu sein (VLC). Zustand, der nur durch eine Position **gewonnen** wird —
/// Freigabe einer Sperre, Start der einmaligen Zählung —, entsteht deshalb nur aus einer Probe
/// mit endlicher Position und ohne ausstehende Landung. Zustand, der nur **verloren** geht (eine
/// laufende Zählung endet beim Verlassen des Abspanns), darf jede Probe beenden; das ist die
/// sichere Richtung.
///
/// Sperre nach „Überspringen“ (uhrfrei): Der Abschnitt bleibt gesperrt, bis eine bestätigte Probe
/// außerhalb `[start, end)` liegt. Landet der Sprung nie, löst sich die Sperre nach
/// `maximumLockTicks` Takten (bei 1-Hz-Takt also ~10 s) — gezählt werden `evaluate`-Aufrufe,
/// auch solche mit ungültiger Position, nicht Wanduhrzeit.
///
/// Ungültige Position (nicht endlich): Der Automat rechnet mit der letzten gültigen Position weiter,
/// aber als **unbestätigte** Probe — alle übrigen Eingaben (Dauer, Autoplay, nächste Folge) und die
/// aktuellen Abschnitte gelten wie in jedem Takt. So kann ein Aussetzer weder Zustand gewinnen noch
/// eine laufende Zählung grundlos beenden, und die Ausgabe folgt stets den aktuellen Grenzen. Es
/// wird nie ein früheres Angebot zwischengespeichert. Ohne bisherige gültige Position: kein Angebot.
public struct SkipOfferState: Sendable, Equatable {
    public private(set) var segments: EpisodeSegments
    /// Der Nutzer hat die Zählung abgebrochen — gilt für die ganze Folge.
    public private(set) var isCountdownCancelled = false
    /// Die einmalige Zählung wurde bereits gestartet (`countdown: true` ausgegeben).
    public private(set) var hasStartedCountdown = false
    /// Die Zählung läuft gerade; endet mit „Abbrechen“ oder sobald der Abspann nicht mehr
    /// angeboten wird (Sprung heraus, Ende des Fensters) und startet danach nie wieder.
    public private(set) var isCountdownRunning = false
    /// Letzte endliche Position; Ersatz für ungültige Proben.
    private var lastValidPosition: TimeInterval?
    /// Gesperrte Abschnitte mit der Zahl der seit „Überspringen“ vergangenen Takte.
    private var locks: [SkipSegmentKind: Int] = [:]

    public init(segments: EpisodeSegments) {
        self.segments = segments
    }

    /// Die Sitzung soll die heutige Zählung am natürlichen Ende unterdrücken (Nutzerentscheid
    /// 2026-11-25: „Abbrechen“ gilt für die ganze Folge).
    public var suppressesEndOfEpisodeAutoplay: Bool { isCountdownCancelled }

    /// Abschnitte treffen später ein (Abruf nach Start); Sperren und Marken bleiben erhalten.
    public mutating func replaceSegments(_ segments: EpisodeSegments) {
        self.segments = segments
        locks = locks.filter { currentSegment($0.key) != nil }
    }

    /// Der Nutzer hat „Überspringen“ gewählt.
    public mutating func didSkip(_ kind: SkipSegmentKind) {
        guard kind != .outro else { return }
        locks[kind] = 0
    }

    /// Der Nutzer hat „Abbrechen“ gewählt — endgültig und idempotent.
    public mutating func didCancelCountdown() {
        isCountdownCancelled = true
        isCountdownRunning = false
    }

    public mutating func evaluate(_ input: SkipOfferInput) -> SkipOffer {
        updateLocks(input)
        var effective = input
        if input.position.isFinite {
            lastValidPosition = input.position
        } else {
            guard let last = lastValidPosition else {
                isCountdownRunning = false
                return .none
            }
            effective.position = last
            // Unbestätigt: aus dieser Probe darf kein Zustand gewonnen werden.
            effective.isAwaitingSeekLanding = true
        }
        return offer(for: effective)
    }

    // MARK: - Intern

    private mutating func offer(for input: SkipOfferInput) -> SkipOffer {
        let duration = SkipSegmentPolicy.knownDuration(input.duration)

        for segment in candidates(duration: duration, hasNextEpisode: input.hasNextEpisode) {
            guard SkipSegmentPolicy.isVisible(segment, at: input.position) else { continue }
            if segment.kind == .outro {
                return outroOffer(segment, input: input, duration: duration)
            }
            if locks[segment.kind] != nil { continue }
            isCountdownRunning = false
            return .skip(kind: segment.kind, target: segment.end)
        }
        isCountdownRunning = false
        return .none
    }

    private static func isConfirmed(_ input: SkipOfferInput) -> Bool {
        input.position.isFinite && !input.isAwaitingSeekLanding
    }

    private func currentSegment(_ kind: SkipSegmentKind) -> SkipSegment? {
        switch kind {
        case .intro: segments.intro
        case .recap: segments.recap
        case .outro: segments.outro
        }
    }

    private mutating func updateLocks(_ input: SkipOfferInput) {
        let confirmed = Self.isConfirmed(input)
        for (kind, ticks) in locks {
            guard let segment = currentSegment(kind) else {
                locks[kind] = nil
                continue
            }
            let elapsed = ticks + 1
            let outside = input.position < segment.start || input.position >= segment.end
            let released = (confirmed && outside) || elapsed >= SkipSegmentPolicy.maximumLockTicks
            locks[kind] = released ? nil : elapsed
        }
    }

    /// Plausible Abschnitte nach Beginn sortiert; bei Überlappung gewinnt der frühere Beginn, der
    /// spätere beginnt erst, wo der frühere endet. Angrenzende Abschnitte bleiben getrennt.
    private func candidates(duration: TimeInterval?, hasNextEpisode: Bool) -> [SkipSegment] {
        SkipSegmentPolicy.verified(segments.all, duration: duration)
            .filter { hasNextEpisode || $0.kind != .outro }
    }

    private mutating func outroOffer(
        _ outro: SkipSegment, input: SkipOfferInput, duration: TimeInterval?
    ) -> SkipOffer {
        // Die Szene-Prüfung nutzt den ungekürzten Abspann, nicht die Überlappungs-Kopie.
        let original = segments.outro ?? outro
        let scene = SkipSegmentPolicy.hasPostCreditsScene(outro: original, duration: duration)
        if scene || isCountdownCancelled || !input.autoplayEnabled { isCountdownRunning = false }
        // Starten nur aus einer bestätigten Probe und nur, wenn die Zählung im Sichtfenster des
        // Knopfs auch auslaufen kann — sonst wäre das einmalige Startrecht verbraucht, ohne dass
        // die Zählung je wirkt.
        let windowLeft = outro.end - SkipSegmentPolicy.visibleLeadOut - input.position
        if !isCountdownRunning, !scene, !isCountdownCancelled, !hasStartedCountdown,
           input.autoplayEnabled, input.isPlaying, Self.isConfirmed(input), let duration,
           duration - input.position >= SkipSegmentPolicy.countdownMinimumRemaining,
           windowLeft >= SkipSegmentPolicy.countdownLength {
            isCountdownRunning = true
            hasStartedCountdown = true
        }
        return .nextEpisode(countdown: isCountdownRunning, postCreditsScene: scene)
    }
}
