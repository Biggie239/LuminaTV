import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Zugang der Sitzung zum Titelstand (B-908 P4b, Plan §25.2). `nil` in den Abhängigkeiten (Vorgabe) heißt: keine
/// Funktion — der Erststart ist wörtlich der Weg der Basis.
public struct TitleResumeAccess {
    /// Was ein Start vom Modell der App braucht, frisch gelesen: Stempel (Einstieg, Sperr- und Katalogzähler,
    /// Tor-Generation) und Sperrstand. `nil` heißt: Das Lese-Tor ist zu — der Aufrufer geht den Basisweg.
    public struct Ticket: Sendable, Equatable {
        public let stamp: TitleDeckStamp
        public let locks: ContentLockSnapshot

        public init(stamp: TitleDeckStamp, locks: ContentLockSnapshot) {
            self.stamp = stamp
            self.locks = locks
        }
    }

    public let ticket: @MainActor (TitleEntryRef) -> Ticket?
    /// Der Titelstand-Leser (läuft abseits des Hauptakteurs).
    public let read: @Sendable (ModelContainer, TitleEntryRef, ContentLockSnapshot) async throws -> TitleStandReading

    public init(
        ticket: @escaping @MainActor (TitleEntryRef) -> Ticket?,
        read: @escaping @Sendable (ModelContainer, TitleEntryRef, ContentLockSnapshot) async throws -> TitleStandReading
    ) {
        self.ticket = ticket
        self.read = read
    }
}

/// Was der Titelzweig des Erststarts festhält, bevor er wartet: den Zugang, den Einstieg und das Ticket des Starts.
struct TitleStart {
    let access: TitleResumeAccess
    let entry: TitleEntryRef
    let ticket: TitleResumeAccess.Ticket
}

/// Wie eine Beobachtung endete. `startDiscarded`: Ihr Erststart des Titelzweigs wurde verworfen — der Auslauf lässt
/// Takt und gespeicherten Fortschritt unberührt (T1), gibt aber die eigenen Ressourcen frei.
struct ObservationOutcome {
    var engineFailed: Bool
    var startDiscarded = false
}

/// Wie ein Versuch endete: die Engine, die er am Ende noch besitzt (`nil`, wenn schon abgebaut), und der Ausgang
/// seiner letzten Beobachtung.
struct AttemptEnd {
    let engine: (any PlaybackEngine)?
    let outcome: ObservationOutcome
}

/// Die Marke eines Erststarts: Versuch, Item und Engine, unter denen er begann.
struct TitleStartMark {
    let attemptID: Int
    let item: PlayableItem
    let engine: ObjectIdentifier
}

/// **Erststart eines Films mit Titelstand** (B-908 P4b, Plan §25.2, Korrekturen T1/T2/T3/T5).
///
/// Der fremde Stand ist hier nur ein **gelesener Wert** zwischen einem `await` und einer synchronen Prüfung (S-P):
/// Versuch, Item, Engine, Verdrängung, Besitz, Abbruch und Stempel gelten noch — dann (und nur dann) folgen Sprung
/// und Takt im selben Zug, ohne `await` dazwischen. Das Ziel der Sitzung bleibt `currentItem`; die Position
/// stammt entweder vom Titel oder vom eigenen Stand.
extension PlayerSessionModel {
    /// Der Titelzweig gilt nur mit Zugang, ungebunden (Film), mit Fortsetzen „automatisch“ und **offenem Lese-Tor
    /// von jetzt** (T3): Sonst `nil`, und der Erststart ist wörtlich der Basisweg.
    func titleStart() -> TitleStart? {
        guard let access = dependencies?.titleResume, activeResumePolicy == .automatic,
              currentItem.kind == .vod, let sourceID = currentItem.sourceID else { return nil }
        let entry = TitleEntryRef.film(sourceID: sourceID, streamID: currentItem.streamID)
        guard let ticket = access.ticket(entry) else { return nil }
        return TitleStart(access: access, entry: entry, ticket: ticket)
    }

    /// - Returns: `false`, wenn der Erststart verworfen wurde (S-P schlug fehl). Die Beobachtung beendet dann ihren
    ///   Durchlauf: Es entsteht weder ein Sprung noch ein Takt für die alte Engine (T1).
    func beginFirstTitlePlayback(_ start: TitleStart, engine newEngine: any PlaybackEngine) async -> Bool {
        let interval = TitleStandSignpost.begin("TitleStartDecision")
        defer { TitleStandSignpost.end(interval) }
        let mark = TitleStartMark(
            attemptID: playbackAttemptID, item: currentItem, engine: ObjectIdentifier(newEngine as AnyObject)
        )
        // Der eingefrorene Stand eines verdrängten Versuchs geht vor und wird hier genau einmal verbraucht
        // (wie in `savedResumePosition`): ohne Lesen, ohne `await`.
        if let frozen = displacedResume {
            displacedResume = nil
            if frozen.streamID == currentItem.streamID {
                return applyTitleStart(resume: frozen.position, engine: newEngine, mark: mark)
            }
        }
        let reading: TitleStandReading
        do {
            reading = try await start.access.read(modelContainer, start.entry, start.ticket.locks)
        } catch {
            // Wie der eigene Leser der Basis: ein Lesefehler heißt kein Fortsetzen.
            logQuietFailure(error, "PlayerSessionModel.titleStand")
            return applyTitleStart(resume: nil, engine: newEngine, mark: mark)
        }
        // S-P: Von hier bis zur Wirkung gibt es keinen `await`.
        guard isTitleStartOwned(mark) else { return false }
        let stampHolds = start.access.ticket(start.entry)?.stamp == start.ticket.stamp
        guard stampHolds else { return await finishWithBaseRead(engine: newEngine, mark: mark) }
        switch TitleStandResolution.start(
            reading, playingStreamID: mark.item.streamID, targetDuration: newEngine.playbackTime?.duration
        ) {
        case .jump(let seconds):
            return applyTitleStart(resume: seconds, engine: newEngine, mark: mark)
        case .noResume:
            return applyTitleStart(resume: nil, engine: newEngine, mark: mark)
        case .ownStand(let own):
            return applyTitleStart(
                resume: PlaybackStartDecision.resumePosition(for: own), engine: newEngine, mark: mark
            )
        case let .offer(own, atSeconds):
            let offer = PendingTitleOffer(
                seconds: atSeconds, mark: mark, entry: start.entry, stamp: start.ticket.stamp, access: start.access
            )
            return applyTitleStart(
                resume: own.flatMap(PlaybackStartDecision.resumePosition(for:)), offer: offer, engine: newEngine, mark: mark
            )
        case .baseRead:
            return await finishWithBaseRead(engine: newEngine, mark: mark)
        }
    }

    /// Der Basisleser des eigenen Standes (unverändert), danach noch einmal S-P.
    private func finishWithBaseRead(engine newEngine: any PlaybackEngine, mark: TitleStartMark) async -> Bool {
        let saved = await savedResumePosition()
        return applyTitleStart(resume: saved, engine: newEngine, mark: mark)
    }

    /// **S-P / S-PO:** die synchrone Prüfung und, nur bei Erfolg, Sprung, Takt und (falls vorhanden) Film-Angebot.
    func applyTitleStart(
        resume: TimeInterval?, offer: PendingTitleOffer? = nil, engine: any PlaybackEngine, mark: TitleStartMark
    ) -> Bool {
        guard isTitleStartOwned(mark), grantProgressRelease(for: engine, attemptID: mark.attemptID) else { return false }
        if let resume { engine.seek(to: resume) }
        progressTask?.cancel()
        progressTask = startProgressTrackingIfNeeded(engine: engine)
        if let offer { publishTitleResumeOffer(offer) }
        return true
    }

    /// Versuch, Item und Engine sind die des Starts, nichts ist verdrängt, das Modell besitzt die Sitzung noch
    /// (kein Abschluss, keine Übergabe an Bild-in-Bild) und der Lauf ist nicht abgebrochen.
    func isTitleStartOwned(_ mark: TitleStartMark) -> Bool {
        guard !Task.isCancelled, holdsOwnership, !endsPlaybackObservation, playbackAttemptID == mark.attemptID,
              currentItem == mark.item, let current = engine else { return false }
        return ObjectIdentifier(current as AnyObject) == mark.engine
    }
}
