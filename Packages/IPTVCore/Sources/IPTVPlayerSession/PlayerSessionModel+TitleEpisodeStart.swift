import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Zugang der Sitzung zum titelweiten Folgenstand beim Erststart einer Serienfolge (B-908 P5e, Plan §29.2, D6, A8).
/// `nil` in den Abhängigkeiten (Vorgabe) heißt: keine Funktion — der Folgenstart ist wörtlich der Weg der Basis.
public struct TitleEpisodeResumeAccess {
    /// Was ein Folgenstart vom Modell der App frisch liest: Deck-Stempel (Einstieg, Sperr- und Katalogzähler,
    /// Tor-Generation), die Folgenlisten-Generation (`SeriesEpisodeListEpoch`, A8) und der Sperrstand.
    /// `nil` heißt: Lese-Tor zu oder kein Serienanker — der Aufrufer geht den Basisweg.
    public struct Ticket: Sendable, Equatable {
        public let deck: TitleDeckStamp
        public let listEpoch: Int
        public let locks: ContentLockSnapshot

        public init(deck: TitleDeckStamp, listEpoch: Int, locks: ContentLockSnapshot) {
            self.deck = deck
            self.listEpoch = listEpoch
            self.locks = locks
        }
    }

    public let ticket: @MainActor (PlayableItem) -> Ticket?
    /// Der Folgenstand-Leser aus P5d (läuft abseits des Hauptakteurs).
    public let read: @Sendable (ModelContainer, PlayableItem, Ticket) async throws -> TitleEpisodeStandReading
    /// Der eigene gespeicherte Fortschritt derselben Folge (Rückfall bei Stempelwechsel oder > 10 % Abweichung).
    public let readOwn: @Sendable (ModelContainer, PlayableItem) async throws -> WatchProgressSnapshot?

    public init(
        ticket: @escaping @MainActor (PlayableItem) -> Ticket?,
        read: @escaping @Sendable (ModelContainer, PlayableItem, Ticket) async throws -> TitleEpisodeStandReading,
        readOwn: @escaping @Sendable (ModelContainer, PlayableItem) async throws -> WatchProgressSnapshot? = Self.liveOwn
    ) {
        self.ticket = ticket
        self.read = read
        self.readOwn = readOwn
    }

    public static let liveOwn: @Sendable (ModelContainer, PlayableItem) async throws -> WatchProgressSnapshot? = { container, item in
        guard item.kind != .live, let sourceID = item.sourceID else { return nil }
        return try await WatchProgressRepository.make(modelContainer: container)
            .progress(streamID: item.streamID, sourceID: sourceID, kind: item.kind)
    }
}

/// **Erststart einer Serienfolge mit titelweitem Folgenstand** (B-908 P5e, Plan §29.2, §29.3 S-PE, D6, A8).
///
/// Ein fremder Stand ist hier nur ein gelesener Wert: nach dem `await` gelten Bindung/Besitz, Schreibkette und
/// Stempel (Sperre, Katalog, Lese-Tor, Folgenlisten-Generation) noch — dann folgt die reine Entscheidung mit der
/// 10-%-Regel (ohne Angebot, D6) und der Sprung im selben synchronen Zug, ohne `await` dazwischen.
extension PlayerSessionModel {
    /// Gebundener Folgenstart über `titleEpisodeResume` (aus `boundResumeFromStore`).
    /// Prüft nach dem `await` Kette, Lebendigkeit und Stempel synchron und liefert die Entscheidung ohne weiteres `await`.
    func readTitleEpisodeBoundResume(
        access: TitleEpisodeResumeAccess,
        ticket: TitleEpisodeResumeAccess.Ticket,
        episode: EpisodeAttemptToken,
        engine: any PlaybackEngine,
        revision: Int
    ) async -> ResumeDecision {
        let interval = TitleStandSignpost.begin("EpisodeStartDecision")
        defer { TitleStandSignpost.end(interval) }
        let chain = segmentRuntime.progressChain
        let key = EpisodeKey(episode.item)
        let (reading, own) = await fetchTitleEpisodeInputs(access: access, item: episode.item, ticket: ticket)
        // S-PE: Von hier bis zum Sprung in `beginFirstBoundPlayback` gibt es keinen `await`.
        guard isLive(episode, engine: engine) else { return .noResume }
        if let pending = chain.unsavedResume(for: key) { return pending }
        if chain.revision(for: key) != revision, let latest = chain.latestDecision(for: key) { return latest }
        let ownResume = own.flatMap(PlaybackStartDecision.resumePosition(for:))
        guard let reading, access.ticket(episode.item) == ticket else {
            return ownResume.map(ResumeDecision.position) ?? .noResume
        }
        let resolved = Self.resolveEpisodeResume(
            reading: reading, item: episode.item, own: own, targetDuration: engine.playbackTime?.duration
        )
        return resolved.map(ResumeDecision.position) ?? .noResume
    }

    /// Liest Fremdstand und eigenen Stand der Folge. Bei Lesefehler am Fremdstand bleibt der eigene Stand erhalten.
    private func fetchTitleEpisodeInputs(
        access: TitleEpisodeResumeAccess, item: PlayableItem, ticket: TitleEpisodeResumeAccess.Ticket
    ) async -> (TitleEpisodeStandReading?, WatchProgressSnapshot?) {
        let reading: TitleEpisodeStandReading?
        do {
            reading = try await access.read(modelContainer, item, ticket)
        } catch {
            logQuietFailure(error, "PlayerSessionModel.titleEpisodeStand")
            reading = nil
        }
        let own: WatchProgressSnapshot?
        do {
            own = try await access.readOwn(modelContainer, item)
        } catch {
            logQuietFailure(error, "PlayerSessionModel.titleEpisodeOwn")
            own = nil
        }
        return (reading, own)
    }

    /// Reine Sprungentscheidung für eine Serienfolge (Plan §29.2, §25.12, D6):
    /// dieselbe 10-%-Regel wie bei Filmen, bekannte Zieldauer, Position vor dem Ende — **ohne Angebot** (`.offer`
    /// fällt auf den eigenen Stand zurück).
    static func resolveEpisodeResume(
        reading: TitleEpisodeStandReading,
        item: PlayableItem,
        own: WatchProgressSnapshot?,
        targetDuration: Double?
    ) -> TimeInterval? {
        let ownResume = own.flatMap(PlaybackStartDecision.resumePosition(for:))
        guard !reading.withheld.contains(item.streamID),
              let numbering = item.episodeNumbering,
              let foreign = reading.foreign[numbering],
              let sourceID = item.sourceID
        else { return ownResume }
        return TitleStandResolution.episodeResume(
            foreign: foreign, sourceID: sourceID, playingStreamID: item.streamID,
            own: own, targetDuration: targetDuration
        )
    }
}
