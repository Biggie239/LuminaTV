import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Zugang der Sitzung zu den Abschnittsmarken (B-907, Plan 3.6 und 11). `nil` in den Abhängigkeiten heißt: keine
/// Abschnittsarbeit (kein Abruf, kein Angebot, kein Takt). Die Folgenbindung gilt seit B-931 trotzdem.
public struct EpisodeSegmentsAccess {
    public let provider: any EpisodeSegmentProviding
    /// IMDb-Nummer der **Serie**, nur aus einem vertrauenswürdigen Detailseiten-Kontext; `nil` heißt Start
    /// ohne Kontext (nur gespeicherte Marken, nie Netz). Die Sitzung liest sie synchron beim Start der
    /// Abschnittsarbeit, nicht bei der Anlage des Zugangs (B-907 PR 5a, R2).
    public let seriesIMDbID: @MainActor () -> String?

    public init(provider: any EpisodeSegmentProviding, seriesIMDbID: @escaping @MainActor () -> String?) {
        self.provider = provider
        self.seriesIMDbID = seriesIMDbID
    }
}

/// Kennzeichen eines veröffentlichten Angebots. Eine Aktion der Oberfläche wirkt nur, wenn ihr Ticket noch das des
/// sichtbaren Angebots ist.
public struct SkipOfferTicket: Equatable, Sendable {
    let serial: Int
}

/// Das sichtbare Angebot samt Ticket.
public struct PresentedSkipOffer: Equatable, Sendable {
    public let offer: SkipOffer
    public let ticket: SkipOfferTicket
}

/// Abschnittsarbeit einer Bindung: Freigabe, Abruf, Takt, Automat.
struct SegmentWork {
    let serial: Int
    let permits: EpisodeSegmentPermitSource
    let engineID: ObjectIdentifier
    var fetchTask: Task<Void, Never>?
    var tickTask: Task<Void, Never>?
    var offerState: SkipOfferState?
}

/// Laufzeit der Abschnittsmarken. Nur Arbeitsspeicher.
@MainActor
struct EpisodeSegmentRuntime {
    /// Die lebende Folgenbindung (`PlayerSessionModel+EpisodeAttempt`, jede Serienfolge seit B-931); `nil` bei Film und Live oder außerhalb einer Folge.
    var attempt: EpisodeAttempt?
    var nextSerial = 0
    var nextWorkSerial = 0
    var offerSerial = 0
    /// **Schreibbesitz** der Engine: das Buch der gebundenen Folge, der die Engine gehört.
    /// Lebt länger als die Bindung — bis die Engine abgebaut oder abgegeben ist —, damit kein Weg nach dem Ende der
    /// Bindung auf den direkten Schreiber der Basis zurückfällt. Item des Buchs ≠ `currentItem`: Zwischenfenster.
    var progressClaim: EpisodeProgressLedger?
    /// Die eine Schreibkette der Sitzung; alle Bücher teilen sie.
    let progressChain = EpisodeProgressChain()
    /// Naht für Tests: liest den gespeicherten Fortsetzpunkt einer Folge. `nil`: der Standard
    /// (`WatchProgressRepository`).
    var savedResumeReader: (@MainActor (PlayableItem) async -> TimeInterval?)?
    /// Autoplay-Einstellung des Versuchs (aus `resolveAndLoad`).
    var autoplayEnabled = false
    /// „Abbrechen“ gilt für die ganze Folge und überlebt Abdeckung und neue Arbeit.
    var countdownCancelledFor: EpisodeKey?
}

/// Takt der Abschnittsmarken: 1 Hz.
let episodeSegmentTick: Duration = .seconds(1)

extension PlayerSessionModel {
    /// Was der Player gerade anbietet; berechnet aus dem einen veröffentlichten Angebot.
    public var skipOffer: SkipOffer { presentedSkipOffer?.offer ?? .none }

    // MARK: - Arbeit starten und widerrufen

    /// Erstes `.playing` (und Neustart nach Abdeckung oder Replay). Nur an der lebenden Bindung und derselben
    /// Engine; unter der Abdeckung aufgeschoben.
    func startSegmentWork(engine startedEngine: any PlaybackEngine) {
        guard let attempt = segmentRuntime.attempt, isLive(attempt.token, engine: startedEngine),
              !attempt.didComplete,
              let access = dependencies?.episodeSegments, let sourceID = currentItem.sourceID
        else { return }
        guard !intentState.isCovered else {
            segmentRuntime.attempt?.resumesWorkAfterCover = true
            return
        }
        revokeSegmentWork()
        segmentRuntime.nextWorkSerial += 1
        let workSerial = segmentRuntime.nextWorkSerial
        let permits = EpisodeSegmentPermitSource()
        // R1: Nur der erste tatsächlich gestartete Abruf eines Versuchs trägt eine Referenz (Netzberechtigung);
        // jede Wiederaufnahme liest nur den Speicher. Die Marke wird im selben synchronen Zug gesetzt, in dem der
        // Auftrag entsteht — ein oben aufgeschobener Erststart hat sie noch nicht verbraucht.
        var reference: EpisodeSegmentReference?
        if !attempt.referenceSpent, let imdbID = access.seriesIMDbID(), let numbering = currentItem.episodeNumbering {
            reference = EpisodeSegmentReference(imdbID: imdbID, numbering: numbering)
        }
        segmentRuntime.attempt?.referenceSpent = true
        let request = EpisodeSegmentRequest(sourceID: sourceID, streamID: currentItem.streamID, reference: reference)
        let permit = permits.permit()
        let provider = access.provider
        var work = SegmentWork(
            serial: workSerial, permits: permits, engineID: ObjectIdentifier(startedEngine as AnyObject)
        )
        work.fetchTask = Task { [weak self] in
            let delivery = await provider.segments(for: request, permit: permit)
            guard let self, !Task.isCancelled, self.isCurrentWork(workSerial) else { return }
            delivery.apply { segments in
                self.installSegments(segments, workSerial: workSerial)
            }
        }
        segmentRuntime.attempt?.work = work
        segmentRuntime.attempt?.resumesWorkAfterCover = false
    }

    /// Widerruft die Freigabe, beendet Abruf und Takt und räumt das Angebot. Die Bindung bleibt.
    func revokeSegmentWork() {
        if let work = segmentRuntime.attempt?.work {
            work.permits.revoke()
            work.fetchTask?.cancel()
            work.tickTask?.cancel()
            segmentRuntime.attempt?.work = nil
        }
        publishSkipOffer(.none)
        clearSegmentMarks()
    }

    /// Jugendschutz-Abdeckung (A2): sofort widerrufen und räumen; Neustart nach der Freigabe merken.
    func suspendSegmentWorkForCover() {
        guard segmentRuntime.attempt != nil else { return }
        if segmentRuntime.attempt?.work != nil { segmentRuntime.attempt?.resumesWorkAfterCover = true }
        revokeSegmentWork()
    }

    /// Abdeckung aufgehoben: Knopf am Ende wieder zeigen, aufgeschobene Arbeit mit frischer Freigabe starten.
    func resumeEpisodeSegmentsAfterCover() {
        guard let attempt = segmentRuntime.attempt, isLive(attempt.token), let engine else { return }
        if attempt.showsEndButton {
            publishSkipOffer(.nextEpisode(countdown: false, postCreditsScene: false))
        }
        // Eine abgeschlossene Folge startet keine Arbeit mehr; ihr Angebot ist der Endknopf.
        if attempt.resumesWorkAfterCover, didBeginPlayback, !attempt.didComplete { startSegmentWork(engine: engine) }
    }

    private func isCurrentWork(_ workSerial: Int) -> Bool {
        guard let attempt = segmentRuntime.attempt, let work = attempt.work, work.serial == workSerial,
              !intentState.isCovered, isLive(attempt.token), let engine
        else { return false }
        return ObjectIdentifier(engine as AnyObject) == work.engineID
    }

    private func installSegments(_ segments: EpisodeSegments, workSerial: Int) {
        guard isCurrentWork(workSerial), let attempt = segmentRuntime.attempt else { return }
        var state = SkipOfferState(segments: segments)
        if segmentRuntime.countdownCancelledFor == EpisodeKey(attempt.token.item) { state.didCancelCountdown() }
        segmentRuntime.attempt?.work?.offerState = state
        evaluateSkipOffer()
        let sleep = attachedDependencies.sleep
        segmentRuntime.attempt?.work?.tickTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await sleep(episodeSegmentTick)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.isCurrentWork(workSerial) else { return }
                self.evaluateSkipOffer()
            }
        }
    }

    // MARK: - Angebot

    /// **Der eine Setzer** des Angebots; vergibt nur bei Wertänderung ein neues Ticket (Lehre aus B-732).
    func publishSkipOffer(_ offer: SkipOffer) {
        guard offer != skipOffer else { return }
        segmentRuntime.offerSerial += 1
        presentedSkipOffer = offer == .none
            ? nil
            : PresentedSkipOffer(offer: offer, ticket: SkipOfferTicket(serial: segmentRuntime.offerSerial))
    }

    /// Ein Takt des Automaten.
    func evaluateSkipOffer() {
        guard var state = segmentRuntime.attempt?.work?.offerState, let engine else { return }
        let time = engine.playbackTime
        let input = SkipOfferInput(
            position: time?.position ?? .nan,
            duration: time?.duration,
            isPlaying: engine.state == .playing,
            hasNextEpisode: nextEpisodeEntry() != nil,
            autoplayEnabled: segmentRuntime.autoplayEnabled,
            isAwaitingSeekLanding: engine.isAwaitingSeekLanding
        )
        let offer = state.evaluate(input)
        segmentRuntime.attempt?.work?.offerState = state
        publishSkipOffer(offer)
        if let workSerial = segmentRuntime.attempt?.work?.serial {
            publishSegmentMarks(forWork: workSerial, duration: time?.duration)
        }
    }

    // MARK: - Markierung (Lesezugang R9-7)

    /// **Der eine Setzer** der Marken. Er nimmt keine fertigen Marken an, sondern leitet sie an der Schreibstelle
    /// synchron aus den Abschnitten der **aktuellen** Arbeit ab und prüft vorher, dass `workSerial` diese Arbeit ist
    /// (lebende Bindung, nicht abgedeckt, dieselbe Engine). Ein verspäteter Aufruf einer ersetzten Arbeit wird
    /// ignoriert und lässt die Marken der aktuellen unberührt. Ohne endliche, positive Dauer entsteht `.none`; die
    /// Rohabschnitte bleiben im Automaten. Geschrieben wird nur bei Wertänderung.
    func publishSegmentMarks(forWork workSerial: Int, duration: TimeInterval?) {
        guard isCurrentWork(workSerial), let segments = segmentRuntime.attempt?.work?.offerState?.segments else {
            return
        }
        storeSegmentMarks(episodeSegmentMarks.updated(segments: segments, duration: duration))
    }

    /// Räumt die Marken; die sichere Richtung, deshalb ohne Prüfung. Nur `revokeSegmentWork` ruft sie.
    private func clearSegmentMarks() { storeSegmentMarks(.none) }

    private func storeSegmentMarks(_ marks: EpisodeSegmentMarks) {
        guard marks != episodeSegmentMarks else { return }
        episodeSegmentMarks = marks
    }

    func nextEpisodeEntry() -> EpisodeAutoplayQueue.Entry? {
        autoplayQueue?.next(after: currentItem.streamID, requiresLocalPlayback: source == nil)
    }

    /// Die eine Prüfung der Aktionen: Ticket des sichtbaren Angebots, nicht abgedeckt, lebende Bindung.
    private func redeem(_ ticket: SkipOfferTicket) -> (SkipOffer, EpisodeAttempt)? {
        guard let shown = presentedSkipOffer, shown.ticket == ticket, !intentState.isCovered,
              let attempt = segmentRuntime.attempt, isLive(attempt.token)
        else { return nil }
        return (shown.offer, attempt)
    }

    // MARK: - Aktionen der Oberfläche

    /// „Überspringen“: springt ans Ende des angebotenen Abschnitts.
    public func skipCurrentSegment(_ ticket: SkipOfferTicket) {
        guard let (offer, _) = redeem(ticket), case let .skip(kind, target) = offer, let engine,
              var state = segmentRuntime.attempt?.work?.offerState
        else { return }
        engine.seek(to: target)
        state.didSkip(kind)
        segmentRuntime.attempt?.work?.offerState = state
        evaluateSkipOffer()
    }

    /// „Abbrechen“ der Zählung im Abspann — gilt für die ganze Folge (Nutzerentscheid 2026-11-25).
    public func cancelCreditsCountdown(_ ticket: SkipOfferTicket) {
        guard let (offer, attempt) = redeem(ticket), case .nextEpisode = offer else { return }
        segmentRuntime.countdownCancelledFor = EpisodeKey(attempt.token.item)
        if var state = attempt.work?.offerState {
            state.didCancelCountdown()
            segmentRuntime.attempt?.work?.offerState = state
        }
        evaluateSkipOffer()
    }

    /// „Nächste Folge“ (Tipp oder abgelaufene Zählung, mit dem Ticket ihres Starts). Läuft über den einen
    /// Abschlussweg (A1): abschließen, falls noch nicht geschehen, dann synchron wechseln.
    public func playNextEpisodeFromCredits(_ ticket: SkipOfferTicket) {
        guard let (offer, attempt) = redeem(ticket), case .nextEpisode = offer, let next = nextEpisodeEntry()
        else { return }
        completeEpisode(attempt.token)
        switchEpisode(to: next.item)
    }

    /// Unterdrückt die heutige Zählung am natürlichen Ende („Abbrechen“ galt für die ganze Folge).
    var suppressesEndOfEpisodeAutoplay: Bool {
        guard let attempt = segmentRuntime.attempt else { return false }
        return segmentRuntime.countdownCancelledFor == EpisodeKey(attempt.token.item)
    }
}
