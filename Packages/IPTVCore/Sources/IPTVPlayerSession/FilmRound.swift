import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Die eine Entscheidung „neue Abspielrunde eines Films beginnt“** (B-908 P5a, Klasse B, Korrektur A3): Erststart
/// (Titelweg und Basisweg), Replay im sichtbaren Player und Replay im abgedockten Bild-in-Bild-Player rufen dieselbe Stelle. Sie
/// hängt nicht am fehlenden Ticker-Handle (ein Film behält seinen Ticker über das Ende hinaus).
///
/// **Nur die eigene Zeile, unabhängig von der Behauptung:** Auch ein Start aus Downloads (ohne Kennung) hebt die Marke seiner
/// eigenen Zeile auf. Die einzige Bedingung ist das Build-Gate von jetzt — Marken entstehen nur bei offenem Gate, ein
/// geschlossenes heißt null zusätzliche Zugriffe. **Der Nutzerschalter wird bewusst nicht geprüft:** Es wird keine fremde Zeile
/// und kein Titelstand berührt, nur die Marke, die diese Zeile selbst in einer früheren Runde bekam; ein ausgeschalteter
/// Schalter darf einen Film, den der Nutzer neu startet, nicht aus „Weiterschauen“ ausgeblendet lassen.
public struct FilmRoundStart: Sendable {
    let streamID: String
    let sourceID: UUID
    /// Die Runde dieses Beginns, **synchron am Auslöser** angelegt: Sie löst die vorige ab, und ab jetzt schreiben alle Fortschritts-
    /// Schreiber des Films mit ihr (der Ticker liest sie bei jedem Schreiben aus dem Halter).
    let round: FilmRoundGuard

    /// `nil` heißt: Es beginnt keine Runde, die etwas aufzuheben hätte (Gate zu, kein Film, keine Quelle) — dann bleibt der Halter
    /// unberührt und es gibt keine Rundenmarke.
    public init?(item: PlayableItem, holder: FilmRoundHolder) {
        guard TitleGroupingReleaseGate.isOpen, item.kind == .vod, let sourceID = item.sourceID else { return nil }
        self.streamID = item.streamID
        self.sourceID = sourceID
        self.round = holder.begin()
    }

    /// Hebt die Marke einer früheren Runde auf. Die Ordnung trägt die Runde selbst (`reactivate(round:)` prüft im Aktor).
    public func lift(container: ModelContainer) async {
        do {
            try await WatchProgressRepository.make(modelContainer: container).reactivate(
                streamID: streamID, sourceID: sourceID, kind: .vod, round: round
            )
        } catch {
            logQuietFailure(error, "FilmRoundStart.lift")
        }
    }
}

/// Erkennt den Beginn einer **neuen** Runde nach einem Ende: das erste `.playing` nach `.ended`. Beide Besitzer (Sitzung und
/// abgedockter Holder) halten einen Wert davon; eine Engine, die schon auf `.ended` steht, wenn die Beobachtung beginnt
/// (Zurückholen aus Bild-in-Bild), zählt als beendet.
public struct FilmRoundTracker: Sendable {
    private var ended: Bool

    public init(engineState: PlaybackState) { ended = engineState == .ended }

    /// `true`, genau einmal, wenn `state` ein `.playing` nach einem Ende ist.
    public mutating func beginsNewRound(after state: PlaybackState) -> Bool {
        if state == .ended { ended = true }
        guard state == .playing, ended else { return false }
        ended = false
        return true
    }
}

extension PlayerSessionModel {
    /// Hebt die Film-Marke der eigenen Zeile am Beginn einer Runde auf. Der Beginn (`round`) wurde am Auslöser festgehalten; ob der
    /// Versuch danach ersetzt wurde, ändert nichts an der Ordnung (ältere Marken gehören zu einer früheren Runde).
    func liftFilmMarker(_ round: FilmRoundStart?, attemptID: Int, engine: any PlaybackEngine) async {
        guard let round else { return }
        await reactivationEntryObserver?()
        guard isCurrentPlayback(attemptID, engine: engine) else { return }
        handedOverReactivations += 1
        await round.lift(container: modelContainer)
    }

    /// Replay: das erste `.playing` nach dem Ende derselben Engine.
    func noteFilmRound(
        _ state: PlaybackState, tracker: inout FilmRoundTracker, engine: any PlaybackEngine
    ) async {
        guard tracker.beginsNewRound(after: state) else { return }
        await liftFilmMarker(FilmRoundStart(item: currentItem, holder: filmRounds), attemptID: playbackAttemptID, engine: engine)
    }
}
