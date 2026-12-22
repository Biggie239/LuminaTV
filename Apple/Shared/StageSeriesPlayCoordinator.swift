import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
import IPTVSync

/// **„Abspielen“ auf einer Serien-Folie der Start-Bühne** (B-979 PR 3): löst asynchron auf, welche Folge gespielt wird, und
/// übergibt das Ergebnis genau einmal an die Startseite — oder gar nicht, wenn es inzwischen nicht mehr gilt.
///
/// **Welche Folge** entscheidet `StageSeriesPlayRule` im Paket (jüngste Aktivität, E13). Die Folgen kommen aus der
/// gespeicherten Folgenliste (Xtream), sonst über den bestehenden Lade-Weg der Serienseite mit Zeitdeckel, bzw. aus dem
/// Katalog (M3U); der Fortschritt aus dem Archiv. **Es gibt keinen neuen Netzweg.**
///
/// **Ein Auftrag vom Tipp bis zur Antwort der Startwahl** (Schutzbedingung): Ein Serien-Start — Player oder Detail-Rückfall —
/// wird nur präsentiert, solange genau sein Auftrag der aktuelle ist und sein Kontext gilt; jeder beendete Auftrag gibt sofort
/// seine eigene Rotationssperre frei. Der Auftrag (`Order`) trägt Identität, erfassten Kontext, Rotationsmarke und — bei
/// offener Startwahl — das Ziel des Dialogs. Er endet **genau einmal** (`end`): Übernahme, Abbruch (Kontextwechsel,
/// Verlassen der Startseite, fremdes Ziel, Sperr-Epoche), Ersetzen durch einen neuen Tipp, Zeitablauf und Fehler (beide
/// ergeben das Seriendetail), Dialog geschlossen oder bestätigt. Danach schreibt nichts mehr für ihn.
@MainActor
final class StageSeriesPlayCoordinator {
    /// Die Serie hinter der Folie.
    enum Series: Sendable {
        case xtream(CachedChannelSnapshot)
        case directory(CachedSeriesSnapshot)
    }

    /// Was aufzulösen ist. `source` fehlt bei der reinen Beschriftung (sie fragt nie das Netz).
    struct Request: Sendable {
        let series: Series
        let sourceID: UUID
        let source: SourceSnapshot?
    }

    /// Die Folge, die gespielt wird. `progress` ist nur bei „Fortsetzen“ gesetzt und löst die Startwahl aus.
    struct Target: Sendable, Equatable {
        let item: PlayableItem
        let resumePolicy: PlaybackResumePolicy
        let progress: WatchProgressSnapshot?
    }

    enum Outcome: Sendable, Equatable {
        case play(Target)
        /// Das Seriendetail: wenn keine Folge bestimmt werden kann.
        case openDetail
    }

    /// Warum ein Auftrag endete (nur für Prüfnaht und Tests lesbar).
    enum EndReason: Equatable {
        case adopted, cancelled, replaced, dialogClosed, dropped
    }

    /// Ein Auftrag: Identität, erfasster Kontext, Rotationsmarke und (bei offener Startwahl) das Ziel des Dialogs.
    final class Order {
        let id = UUID()
        let capture: StageSeriesPlayCapture
        let owner = UUID()
        fileprivate(set) var choiceTargetID: String?
        fileprivate var task: Task<Void, Never>?
        fileprivate let hold: (UUID, Bool) -> Void
        fileprivate let discardChoice: @MainActor () -> Void

        fileprivate init(capture: StageSeriesPlayCapture, hold: @escaping (UUID, Bool) -> Void, discardChoice: @escaping @MainActor () -> Void) {
            self.capture = capture
            self.hold = hold
            self.discardChoice = discardChoice
        }
    }

    /// Was die Startseite einem Auftrag mitgibt: Prüfung der Lage von jetzt (Schreibstelle), Rotationssperre je Besitzer,
    /// Verwerfen des Dialog-Ziels und die Übernahme selbst.
    struct Callbacks {
        let permits: @MainActor (StageSeriesPlayCapture) -> Bool
        let hold: (UUID, Bool) -> Void
        let discardChoice: @MainActor () -> Void
        let adopt: @MainActor (Outcome) -> Void
    }

    /// Die Lesewege — im Betrieb die der App, gehostete Tests tauschen sie.
    struct Dependencies: Sendable {
        /// Die gespeicherte Folgenliste (Quelle, Serie); ein Lesefehler ist ein Fehltreffer.
        var cachedList: @Sendable (UUID, String) async -> XtreamSeriesInfo?
        /// Der bestehende Lade-Weg der Serienseite (Anbieter, bei Verbindungsfehlern der Speicher).
        var loadList: @Sendable (String, SourceSnapshot) async throws -> XtreamSeriesInfo
        var directoryEpisodes: @Sendable (UUID, String, String?) async throws -> [CachedChannelSnapshot]
        /// Fortschrittsstände je Folgen-Kennung; ein Lesefehler wirft (er wird nie als „kein Fortschritt“ gedeutet).
        var snapshots: @Sendable ([String], UUID) async throws -> [String: WatchProgressSnapshot]
        var netTimeout: Duration = .seconds(8)

        static func live(container: ModelContainer) -> Dependencies {
            Dependencies(
                cachedList: { sourceID, seriesID in
                    (try? await SeriesEpisodeListCache.make(modelContainer: container).cached(
                        sourceID: sourceID, seriesID: seriesID
                    ))?.info
                },
                loadList: { seriesID, source in
                    try await SeriesDetailLoading.live.loadSeries(seriesID, source, container).info
                },
                directoryEpisodes: { sourceID, seriesKey, groupTitle in
                    try await ChannelCacheRepository.make(modelContainer: container).seriesEpisodes(
                        sourceID: sourceID, seriesKey: seriesKey, groupTitle: groupTitle, seasonNumber: nil
                    )
                },
                snapshots: { streamIDs, sourceID in
                    try await WatchProgressRepository.make(modelContainer: container).progressSnapshots(
                        streamIDs: streamIDs, sourceID: sourceID, kind: .series
                    )
                }
            )
        }
    }

    fileprivate struct TimedOutError: Error {}

    /// Der laufende Auftrag; `nil`, wenn keiner läuft.
    private(set) var current: Order?
    /// Warum der jüngste Auftrag endete (Prüfnaht).
    private(set) var lastEnd: EndReason?

    /// Läuft gerade ein Auftrag (aufgelöst oder mit offener Startwahl)?
    var isResolving: Bool { current != nil }

    /// Startet die Auflösung. `callbacks.hold` hält die Rotation der Bühne für die Dauer des Auftrags (je Besitzer);
    /// `discardChoice` verwirft das Ziel der Startwahl in der Startseite, wenn der Auftrag mit offenem Dialog endet.
    /// - Returns: `false`, wenn für dieselbe Folie schon aufgelöst wird (Doppeltipp) — dann geschieht nichts. Ein Tipp auf eine
    ///   andere Folie oder bei offener Startwahl ersetzt den alten Auftrag.
    @discardableResult
    func start(
        _ request: Request, capture: StageSeriesPlayCapture, dependencies: Dependencies, callbacks: Callbacks
    ) -> Bool {
        if let running = current {
            if running.capture.slideID == capture.slideID, running.choiceTargetID == nil { return false }
            end(running, .replaced)
        }
        let order = Order(capture: capture, hold: callbacks.hold, discardChoice: callbacks.discardChoice)
        current = order
        callbacks.hold(order.owner, true)
        order.task = Task { @MainActor [weak self] in
            let outcome = await Self.outcome(for: request, dependencies: dependencies)
            // Schreibstelle: Der Auftrag muss der aktuelle sein (nicht beendet, ersetzt, abgebrochen) und die Lage von jetzt
            // muss es erlauben; kein `await` mehr bis zur Übernahme.
            guard let self, self.current === order, !Task.isCancelled else { return }
            guard callbacks.permits(capture) else {
                self.end(order, .dropped)
                return
            }
            if case .play(let target) = outcome, PlaybackStartDecision.requiresChoice(for: target.progress) {
                // Der Auftrag bleibt bis zur Antwort der Startwahl (und mit ihm die Rotationssperre).
                order.choiceTargetID = target.item.id
            } else {
                self.end(order, .adopted)
            }
            callbacks.adopt(outcome)
        }
        return true
    }

    /// Kontextwechsel (Verlassen der Startseite, fremdes Ziel, Sperr-Epoche, Quelle): beendet den Auftrag sofort.
    func cancel() {
        if let current { end(current, .cancelled) }
    }

    /// Die Startseite zeigt jetzt diese Folie: Gilt der Auftrag einer anderen, endet er.
    func slideShown(_ slideID: String) {
        if let current, current.capture.slideID != slideID { end(current, .cancelled) }
    }

    /// Die Startwahl wurde geschlossen, ohne zu antworten („Abbrechen“, Wegwischen): Der Auftrag endet und verwirft das Ziel.
    /// Antworten laufen über `settleChoice` und beenden den Auftrag vorher.
    func choiceClosed() {
        if let current, current.choiceTargetID != nil { end(current, .dialogClosed) }
    }

    /// **Zweite Schreibstelle:** Die Startwahl wurde beantwortet. Gehört das Ziel `targetID` diesem Auftrag, endet er hier
    /// (Rotation frei) und `permits` entscheidet mit der Lage von jetzt, ob gestartet werden darf.
    /// - Returns: `nil`, wenn das Ziel nicht von der Bühne stammt (die gemeinsame Startwahl läuft wie bisher); sonst das Urteil.
    func settleChoice(
        targetID: String?, permits: @MainActor (StageSeriesPlayCapture) -> Bool
    ) -> Bool? {
        guard let current, let owned = current.choiceTargetID, owned == targetID else { return nil }
        let allowed = permits(current.capture)
        end(current, allowed ? .adopted : .dropped, discardsChoice: false)
        return allowed
    }

    /// Das eine Ende eines Auftrags: Er verliert seine Gültigkeit (spätere Rückläufe finden ihn nicht mehr), seine eigene
    /// Rotationssperre wird freigegeben, ein offener Dialog verworfen. Wiederholte Aufrufe sind wirkungslos.
    private func end(_ order: Order, _ reason: EndReason, discardsChoice: Bool = true) {
        guard current === order else { return }
        current = nil
        lastEnd = reason
        order.task?.cancel()
        order.hold(order.owner, false)
        if discardsChoice, order.choiceTargetID != nil { order.discardChoice() }
        order.choiceTargetID = nil
    }

    // MARK: - Auflösung

    /// Das Ergebnis eines Tipps: die Folge, sonst — bei jedem Fehler und jeder fehlenden Antwort — das Seriendetail.
    static func outcome(for request: Request, dependencies: Dependencies) async -> Outcome {
        do {
            guard let resolved = try await resolve(request, dependencies: dependencies, allowsNetwork: true) else {
                return .openDetail
            }
            let isResume = resolved.pick.action == .resume
            return .play(Target(
                item: resolved.item,
                resumePolicy: isResume ? .automatic : resolved.pick.action.playbackResumePolicy,
                progress: isResume ? resolved.snapshot : nil
            ))
        } catch {
            return .openDetail
        }
    }

    /// Nur für die Beschriftung: der Stand der Folge, die „Abspielen“ fortsetzen würde — **ohne Netz**, nie mit Fehlerfolge.
    /// `nil` heißt „Abspielen“ (kein Fortschritt, keine gespeicherte Liste, Lesefehler).
    static func labelSnapshot(for request: Request, dependencies: Dependencies) async -> WatchProgressSnapshot? {
        guard let resolved = try? await resolve(request, dependencies: dependencies, allowsNetwork: false),
              resolved.pick.action == .resume else { return nil }
        return resolved.snapshot
    }

    private struct Resolved {
        let pick: StageSeriesPlayRule.Pick
        let item: PlayableItem
        let snapshot: WatchProgressSnapshot?
    }

    /// `nil`: keine spielbare Folge bestimmbar (leere Liste, keine Liste ohne Netz). Wirft bei Lese- und Netzfehlern.
    private static func resolve(
        _ request: Request, dependencies: Dependencies, allowsNetwork: Bool
    ) async throws -> Resolved? {
        switch request.series {
        case .xtream(let channel):
            return try await resolveXtream(channel, request: request, dependencies: dependencies, allowsNetwork: allowsNetwork)
        case .directory(let series):
            return try await resolveDirectory(series, request: request, dependencies: dependencies)
        }
    }

    private static func resolveXtream(
        _ channel: CachedChannelSnapshot, request: Request, dependencies: Dependencies, allowsNetwork: Bool
    ) async throws -> Resolved? {
        let seriesID = channel.streamID
        var info = await dependencies.cachedList(request.sourceID, seriesID)
        try Task.checkCancellation()
        if info == nil {
            guard allowsNetwork, let source = request.source else { return nil }
            info = try await withTimeout(dependencies.netTimeout) { try await dependencies.loadList(seriesID, source) }
        }
        guard let info else { return nil }
        let episodes = StageSeriesPlayRule.episodes(from: info)
        let snapshots = try await dependencies.snapshots(episodes.map(\.streamID), request.sourceID)
        guard let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: snapshots),
              let provider = info.episodesBySeasonNumber.values.joined().first(where: { $0.id.map(String.init) == pick.episode.streamID }),
              let item = PlayableItem(
                  episode: provider, seriesTitle: channel.name, sourceID: request.sourceID,
                  parentSeriesStreamID: seriesID, titleKey: channel.titleKey
              ) else { return nil }
        return Resolved(pick: pick, item: item, snapshot: snapshots[pick.episode.streamID])
    }

    private static func resolveDirectory(
        _ series: CachedSeriesSnapshot, request: Request, dependencies: Dependencies
    ) async throws -> Resolved? {
        let rows = try await dependencies.directoryEpisodes(request.sourceID, series.seriesKey, series.groupTitle)
        let episodes = StageSeriesPlayRule.episodes(fromDirectory: rows.map {
            StageSeriesPlayRule.DirectoryRow(streamID: $0.streamID, season: $0.seasonNumber, number: $0.episodeNumber)
        })
        let snapshots = try await dependencies.snapshots(episodes.map(\.streamID), request.sourceID)
        guard let pick = StageSeriesPlayRule.pick(episodes: episodes, snapshots: snapshots),
              let index = episodes.firstIndex(where: { $0.id == pick.episode.id }) else { return nil }
        let row = rows[index]
        let item = PlayableItem(
            channelSnapshot: row, title: row.name, seriesTitle: series.displayTitle, directoryTitleKey: series.titleKey
        )
        return Resolved(pick: pick, item: item, snapshot: snapshots[pick.episode.streamID])
    }

    /// Der Zeitdeckel für den Netzabruf: Nach `limit` kehrt der Aufruf **sofort** mit `TimedOut` zurück — er wartet nicht auf
    /// den Lader. Dieser läuft in einem eigenen Task weiter und darf noch seinen Speicher beschreiben (bestehendes Verhalten
    /// des Laders); sein späteres Ergebnis wird nirgends mehr gelesen. **Abbruch** dagegen — auch vor dem Eintritt oder vor
    /// der Registrierung der Tasks — startet den Lader nie bzw. bricht ihn ab.
    private static func withTimeout<T: Sendable>(
        _ limit: Duration, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let race = FirstResult<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.attach(continuation)
                let work = Task {
                    // Erst starten, wenn der Wettlauf noch läuft: ein Abbruch vor dem Start lässt den Lader ruhen.
                    guard race.mayStartWork() else { return }
                    do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
                }
                let timer = Task {
                    try? await Task.sleep(for: limit)
                    race.timeOut()
                }
                race.setTasks(work: work, timer: timer)
            }
        } onCancel: {
            race.cancel()
        }
    }
}

/// Das erste Ergebnis eines Wettlaufs, genau einmal zugestellt. **Ein einziger Endzustand unter der Sperre:**
/// `running` → `done` (Ergebnis des Laders), `timedOut` (Zeitablauf: der Lader darf weiterlaufen und seinen Speicher
/// beschreiben) oder `cancelled` (Abbruch: der Lader wird abgebrochen bzw. startet gar nicht).
private final class FirstResult<T: Sendable>: @unchecked Sendable {
    private enum State { case running, done, timedOut, cancelled }

    private let lock = NSLock()
    private var state = State.running
    private var continuation: CheckedContinuation<T, any Error>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func attach(_ continuation: CheckedContinuation<T, any Error>) {
        let cancelled = lock.withLock { () -> Bool in
            self.continuation = continuation
            return state == .cancelled
        }
        // Abbruch vor dem Anhängen: Die Fortsetzung wird jetzt zugestellt.
        if cancelled { deliver(.failure(CancellationError())) }
    }

    func mayStartWork() -> Bool { lock.withLock { state == .running } }

    func setTasks(work: Task<Void, Never>, timer: Task<Void, Never>) {
        let state = lock.withLock { () -> State in
            self.work = work
            self.timer = timer
            return self.state
        }
        // Wer schon entschieden ist, braucht keinen Zeitgeber; ein Abbruch vor der Registrierung bricht auch den Lader ab.
        if state != .running { timer.cancel() }
        if state == .cancelled { work.cancel() }
    }

    func finish(_ result: Result<T, any Error>) {
        guard transition(to: .done) else { return }
        deliver(result)
    }

    func timeOut() {
        guard transition(to: .timedOut) else { return }
        deliver(.failure(StageSeriesPlayCoordinator.TimedOutError()))
    }

    func cancel() {
        guard transition(to: .cancelled) else { return }
        lock.withLock { work }?.cancel()
        deliver(.failure(CancellationError()))
    }

    private func transition(to new: State) -> Bool {
        lock.withLock {
            guard state == .running else { return false }
            state = new
            return true
        }
    }

    private func deliver(_ result: Result<T, any Error>) {
        let (resume, timer) = lock.withLock { () -> (CheckedContinuation<T, any Error>?, Task<Void, Never>?) in
            defer { continuation = nil }
            return (continuation, self.timer)
        }
        timer?.cancel()
        resume?.resume(with: result)
    }
}
