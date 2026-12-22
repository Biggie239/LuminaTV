import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Kontrollierte Wanduhr für Angebot, Abschnitte und Anzeige (B-891).
final class ArchiveTestClock: Sendable {
    private let value: Mutex<Date>

    init(_ start: Date) { value = Mutex(start) }

    func now() -> Date { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// Archiv-Auflösung ohne Netz: protokolliert Abschnittsbeginn und Minuten, nie Zugangsdaten.
actor ArchiveResolverFake {
    struct Call: Equatable {
        let start: Date
        let minutes: Int
    }

    private(set) var calls: [Call] = []
    private var error: ResolveError?
    /// Hält Auflösungen an, bis der Test das Tor öffnet (B-891 PR 3b: Ereignisse während des Auflösens).
    private var gate: SessionTestSignal?

    func setError(_ error: ResolveError?) { self.error = error }

    func hold(until gate: SessionTestSignal) { self.gate = gate }

    func resolve(start: Date, minutes: Int) async throws -> URL {
        calls.append(Call(start: start, minutes: minutes))
        if let gate { await gate.wait() }
        if let error { throw error }
        return URL(string: "https://example.invalid/timeshift/u/p/\(minutes)/stamp/101.ts")!
    }
}

/// Ein Live-Sender mit Archiv, Programm und Serverzeitzone — und ein Treiber, der wie
/// `.task(id: resolveAttempt)` in `PlayerScreen` je neuem Versuch einen Ladelauf startet.
@MainActor
final class ArchiveFixture {
    /// Sendungsbeginn an einer vollen Minute (1_699_999_980 = 28_333_333 × 60).
    static let programmeStart = Date(timeIntervalSince1970: 1_699_999_980)

    let harness: SessionHarness
    let clock: ArchiveTestClock
    let archiveResolver: ArchiveResolverFake
    let programmeStart: Date
    private var runs: [Task<Void, Never>] = []
    private var drivenAttempt = -1

    var model: PlayerSessionModel { harness.model }

    /// - Parameters:
    ///   - startOffset: Sekunden nach voller Minute, an denen die Sendung beginnt.
    ///   - minutesIn: wie lange die Sendung beim Start schon läuft.
    init(
        isOffered: Bool = true,
        startOffset: TimeInterval = 0,
        programmeMinutes: Double = 120,
        minutesIn: Double = 30,
        archiveDays: Int = 3,
        sourceKind: SourceKind = .xtream,
        timeZoneID: String? = "Europe/Berlin",
        episodeSegments: EpisodeSegmentsAccess? = nil
    ) throws {
        let start = Self.programmeStart.addingTimeInterval(startOffset)
        programmeStart = start
        let clock = ArchiveTestClock(start.addingTimeInterval(minutesIn * 60))
        let archiveResolver = ArchiveResolverFake()
        self.clock = clock
        self.archiveResolver = archiveResolver
        let source = makeSessionSource(kind: sourceKind)
        let item = PlayableItem(
            streamID: "101", title: "Das Erste", kind: .live, sourceID: source.id,
            tvgID: "das.de", archiveDays: archiveDays
        )
        harness = try SessionHarness(
            item: item, source: source,
            archive: PlayerSessionModel.ArchiveAccess(
                isOffered: isOffered,
                now: { clock.now() },
                resolveURL: { _, _, start, minutes, _ in try await archiveResolver.resolve(start: start, minutes: minutes) }
            ),
            episodeSegments: episodeSegments
        )
        let context = ModelContext(harness.container)
        context.insert(CachedProgramme(
            channelTvgID: "das.de", title: "Sendung", start: start,
            stop: start.addingTimeInterval(programmeMinutes * 60), sourceID: source.id
        ))
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date(timeIntervalSince1970: 1))
        meta.serverTimeZoneID = timeZoneID
        context.insert(meta)
        try context.save()
    }

    /// Startet je neuem `resolveAttempt` einen Versuch. Der vorige läuft aus, sobald der neue seine
    /// Engine abbaut — dasselbe Muster wie `rebuildOfTheSameSourceKeepsTheHold`; so übernimmt der
    /// neue Versuch die Sperre, bevor der alte freigibt.
    func pump() {
        guard model.resolveAttempt != drivenAttempt else { return }
        drivenAttempt = model.resolveAttempt
        let model = model
        runs.append(Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) })
    }

    /// Wartet, bis die `count`-te Engine gebaut und die aktuelle ist.
    func awaitEngine(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> FakePlaybackEngine {
        await sessionWaitUntil("Engine \(count) wird gebaut", sourceLocation: sourceLocation) {
            harness.factory.engines.count >= count && model.engine === harness.factory.engines.last
        }
        return try #require(harness.factory.engines.last, sourceLocation: sourceLocation)
    }

    /// Live läuft mit erstem Bild, das Angebot ist berechnet.
    func startLive() async throws -> FakePlaybackEngine {
        await harness.resolver.setResult(.success(URL(string: "https://example.invalid/live/101.ts")!))
        pump()
        let engine = try await awaitEngine(1)
        engine.emit(.playing)
        await sessionWaitUntil("erstes Live-Bild") { model.playbackState == .playing }
        await model.refreshArchiveOffer()
        return engine
    }

    /// Von vorn starten und die Archiv-Engine bis zum ersten Bild bringen.
    func startArchive(firstImage: Bool = true) async throws -> FakePlaybackEngine {
        let before = harness.factory.engines.count
        model.startCurrentProgrammeFromBeginning()
        pump()
        let engine = try await awaitEngine(before + 1)
        if firstImage { try await showFirstImage(engine) }
        return engine
    }

    func showFirstImage(_ engine: FakePlaybackEngine) async throws {
        engine.emit(.playing)
        await sessionWaitUntil("erstes Archiv-Bild") { model.archivePlayback?.didShowFirstImage == true }
    }

    /// Lässt die Sitzung eine Meldung verarbeiten und den Folgeversuch (falls einer entsteht) laufen.
    func deliver(_ state: PlaybackState, to engine: FakePlaybackEngine) async {
        let attempt = model.resolveAttempt
        engine.emit(state)
        await sessionDrain(yields: 200)
        if model.resolveAttempt != attempt { pump() }
    }

    func finish() async {
        model.handleDisappear(isPiPActive: false)
        for engine in harness.factory.engines { engine.finishStateStream() }
        for run in runs { run.cancel() }
        for run in runs { await run.value }
    }
}

/// B-891 PR 3c: Engine mit Vorauslade-Fähigkeit. Bildet den Vertrag aus `ArchiveStandbyCapable`
/// nach, ohne Player: Status, Übernahme mit `.buffering` und die Prüfung direkt vor dem Entstummen.
@MainActor
final class FakeStandbyPlaybackEngine: FakePlaybackEngine, ArchiveStandbyCapable {
    var isArchiveTransferComplete = false
    var archiveStandbyStatus: ArchiveStandbyStatus = .none
    var acceptsStandbyPreparation = true
    private(set) var prepareCalls: [(media: MediaItem, generation: Int)] = []
    private(set) var takeoverCalls: [Int] = []
    private(set) var discardCount = 0
    /// Ergebnis jeder Prüfung vor dem Entstummen (`true` = Ton freigegeben).
    private(set) var unmuteDecisions: [Bool] = []
    private var audioGate: (@MainActor () -> Bool)?
    /// Der Rückruf, mit dem die Engine den Abbruch der Übernahme (B ohne Bild) meldet (K3).
    private(set) var declinedCallback: (@MainActor () -> Void)?
    /// Die Zustimmung der Sitzung (`mayStartAudio`) der laufenden Übernahme — wie die Engine sie jedes Mal frisch fragt.
    private(set) var consentCallback: (@MainActor () -> Bool)?
    /// E1 und E3: Hat das Medium je ein Bild gezeigt, und was erwartet die Spurlage?
    var mediumShowedPicture = true
    var pictureExpectation: PlaybackRunGate.PictureExpectation = .unknown
    /// Erzwingt die typisierte Antwort der Engine (`.noPicture` usw.), ohne dass sie wechselt.
    var takeoverRefusal: ArchiveTakeoverAnswer?

    func prepareArchiveStandby(_ media: MediaItem, generation: Int) -> Bool {
        callLog.append("prepare")
        prepareCalls.append((media, generation))
        guard acceptsStandbyPreparation, archiveStandbyStatus == .none, isArchiveTransferComplete else { return false }
        archiveStandbyStatus = .preparing(generation: generation)
        return true
    }

    func takeOverArchiveStandby(
        generation: Int, mayStartAudio: @escaping @MainActor () -> Bool, declined: @escaping @MainActor () -> Void
    ) -> ArchiveTakeoverAnswer {
        callLog.append("takeover")
        takeoverCalls.append(generation)
        guard state == .ended, archiveStandbyStatus == .ready(generation: generation) else { return .notReady }
        if let takeoverRefusal { return takeoverRefusal }
        guard mayStartAudio() else { return .denied }
        archiveStandbyStatus = .none
        audioGate = mayStartAudio
        consentCallback = mayStartAudio
        declinedCallback = declined
        hasDisplayedPictureOfCurrentMedia = false
        mediaPositionFraction = nil
        emit(.buffering)
        return .taken
    }

    func discardArchiveStandby() {
        callLog.append("discard")
        discardCount += 1
        archiveStandbyStatus = .none
    }

    /// B steht pausiert bereit (die echte Engine erfährt das aus Bs `.paused`).
    func markStandbyReady() {
        guard case .preparing(let generation) = archiveStandbyStatus else { return }
        archiveStandbyStatus = .ready(generation: generation)
    }

    /// B wurde vom Anbieter abgelehnt.
    func markStandbyFailed() {
        guard case .preparing(let generation) = archiveStandbyStatus else { return }
        archiveStandbyStatus = .failed(generation: generation)
    }

    /// Erstes Bild des übernommenen B: die Prüfung direkt vor dem Entstummen, dann `.playing`.
    func showStandbyPicture() {
        hasDisplayedPictureOfCurrentMedia = true
        if let gate = audioGate {
            audioGate = nil
            unmuteDecisions.append(gate())
        }
        emit(.playing)
    }
}
