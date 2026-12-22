import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVDownloads
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Ladenaht der gehosteten Serien-Tests (B-908 P4c-1): liefert je Serien-Kennung eine feste Folgenliste oder einen
/// Fehler, zählt Aufrufe und kann Antworten je Kennung anhalten (auch den Fortschrittsabruf).
final class SeriesLoadScript: @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var infos: [String: XtreamSeriesInfo] = [:]
    private var errors: [String: Error] = [:]
    private var storedAt: [String: Date] = [:]
    private var holdIDs: Set<String> = []
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var recorded: [String] = []
    private var holdProgress = false
    private var holdNextProgress = 0
    private var heldProgress: [CheckedContinuation<Void, Never>] = []
    private var progressCalls = 0
    private var progressReturned = 0
    private var overrides: [String: @Sendable (String, SourceSnapshot, ModelContainer) async throws -> SeriesInfoLoadResult] = [:]

    var calls: [String] { lock.withLock { recorded } }
    func set(_ info: XtreamSeriesInfo, for id: String, storedAt date: Date? = nil) {
        lock.withLock { infos[id] = info; errors[id] = nil; storedAt[id] = date }
    }
    func fail(_ id: String, with error: Error) { lock.withLock { errors[id] = error } }
    func hold(_ id: String, _ on: Bool) { lock.withLock { if on { holdIDs.insert(id) } else { holdIDs.remove(id) } } }
    func holdProgress(_ on: Bool) { lock.withLock { holdProgress = on } }
    /// Hält die nächsten `count` Fortschrittsabrufe einzeln an (jeder liest sofort, liefert aber erst nach seiner Freigabe).
    func holdNextProgress(_ count: Int) { lock.withLock { holdNextProgress = count } }
    var progressCallCount: Int { lock.withLock { progressCalls } }
    /// Zahl der Fortschrittsabrufe, die ihr Ergebnis bereits an die Seite zurückgegeben haben (nach der Freigabe).
    var progressReturns: Int { lock.withLock { progressReturned } }
    var heldProgressCount: Int { lock.withLock { heldProgress.count } }
    /// Ersetzt den Abruf einer Serie durch einen eigenen (etwa den echten Lader mit Dauerspeicher).
    func override(_ id: String, _ load: @escaping @Sendable (String, SourceSnapshot, ModelContainer) async throws -> SeriesInfoLoadResult) {
        lock.withLock { overrides[id] = load }
    }

    /// Gibt den `index`-ten angehaltenen Fortschrittsabruf frei (in der Reihenfolge des Anhaltens, ab 0).
    func releaseProgress(call index: Int) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard heldProgress.indices.contains(index) else { return nil }
            return heldProgress.remove(at: index)
        }
        waiting?.resume()
    }

    func release(_ id: String) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holdIDs.remove(id)
            defer { held[id] = [] }
            return held[id] ?? []
        }
        waiting.forEach { $0.resume() }
    }

    func releaseProgress() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holdProgress = false
            defer { heldProgress = [] }
            return heldProgress
        }
        waiting.forEach { $0.resume() }
    }

    var loading: SeriesDetailLoading {
        SeriesDetailLoading(
            loadSeries: { [self] id, source, container in
                if let custom = lock.withLock({ overrides[id] }) {
                    lock.withLock { recorded.append(id) }
                    return try await custom(id, source, container)
                }
                // swiftlint:disable:next large_tuple
                let (info, error, date, hold) = lock.withLock { () -> (XtreamSeriesInfo?, Error?, Date?, Bool) in
                    recorded.append(id)
                    return (infos[id], errors[id], storedAt[id], holdIDs.contains(id))
                }
                if hold { await withCheckedContinuation { c in lock.withLock { held[id, default: []].append(c) } } }
                if let error { throw error }
                guard let info else { throw SeriesLoadError.badResponse }
                return SeriesInfoLoadResult(info: info, storedAt: date)
            },
            readProgress: { [self] container, ids, sourceID in
                // Gelesen wird sofort, geliefert erst nach der Freigabe: Ein angehaltener Abruf trägt den Stand seiner Anfrage.
                let repository = WatchProgressRepository.make(modelContainer: container)
                let result = (try? await repository.progressSnapshots(streamIDs: ids, sourceID: sourceID, kind: .series)) ?? [:]
                let hold = lock.withLock { () -> Bool in
                    progressCalls += 1
                    if holdProgress { return true }
                    if holdNextProgress > 0 { holdNextProgress -= 1; return true }
                    return false
                }
                if hold { await withCheckedContinuation { c in lock.withLock { heldProgress.append(c) } } }
                lock.withLock { progressReturned += 1 }
                return result
            }
        )
    }
}

final class SeriesAccessCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func hit() { lock.withLock { value += 1 } }
}

/// Der Navigationsstand eines Hosts: Er lässt die Hülle für einen anderen Einstieg wiederverwenden (HS13).
@Observable @MainActor final class SeriesNavigator {
    var snapshot: CachedChannelSnapshot
    init(snapshot: CachedChannelSnapshot) { self.snapshot = snapshot }
}

struct SeriesEntryHost: View {
    let navigator: SeriesNavigator
    let source: SourceSnapshot
    let preferred: String?
    let reader: DetailVersionDeckReader
    let access: @Sendable () -> TMDBAccess?
    let loading: SeriesDetailLoading
    let mode: DetailVersionVisit
    let probe: SeriesVersionProbe

    var body: some View {
        SeriesDetailEntry(
            snapshot: navigator.snapshot, source: source, preferredEpisodeStreamID: preferred,
            readDeck: { [reader] _, ref, _, _ in try await reader.read(ref) },
            makeTMDBAccess: access, loading: loading, visit: mode, probe: probe
        )
    }
}

/// Zählt die Aufrufe eines Spionage-Download-Controllers (HS21).
final class SeriesDownloadSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var enqueued: [DownloadRequest] = []
    private var retried: [UUID] = []
    private var removed: [UUID] = []
    private var holdNetwork = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var networkReturned = 0
    private var storedArtwork: [UUID: URL] = [:]
    private var storedOrder: [UUID] = []
    private var lookups = 0
    private var holdLookups = false
    private var heldLookups: [CheckedContinuation<Void, Never>] = []
    private var lookupsReturned = 0
    var enqueues: [DownloadRequest] { lock.withLock { enqueued } }
    var retries: [UUID] { lock.withLock { retried } }
    var removals: [UUID] { lock.withLock { removed } }
    /// Zahl der angehaltenen Netzabfragen (Eintritt in die gehaltene Operation) und der zurückgekehrten.
    var heldNetworkCount: Int { lock.withLock { held.count } }
    var networkReturns: Int { lock.withLock { networkReturned } }
    /// Die Vorschaubild-Naht: abgelegte Bilder in der Reihenfolge, Zahl der Abfragen, angehaltene und zurückgekehrte.
    var storedArtworkIDs: [UUID] { lock.withLock { storedOrder } }
    var artworkLookups: Int { lock.withLock { lookups } }
    var heldLookupCount: Int { lock.withLock { heldLookups.count } }
    var lookupReturns: Int { lock.withLock { lookupsReturned } }
    func holdNetwork(_ on: Bool) { lock.withLock { holdNetwork = on } }
    func holdArtworkLookups(_ on: Bool) { lock.withLock { holdLookups = on } }
    func releaseNetwork() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holdNetwork = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }
    func releaseArtworkLookups() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holdLookups = false
            defer { heldLookups = [] }
            return heldLookups
        }
        waiting.forEach { $0.resume() }
    }

    var controller: DownloadUIController {
        DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            enqueue: { [self] request in lock.withLock { enqueued.append(request) }; return nil },
            retryDownload: { [self] id, _, _ in lock.withLock { retried.append(id) }; return .done },
            removeIdleDownload: { [self] id in lock.withLock { removed.append(id) }; return .done },
            networkClass: { [self] in
                if lock.withLock({ holdNetwork }) { await withCheckedContinuation { c in lock.withLock { held.append(c) } } }
                lock.withLock { networkReturned += 1 }
                return .expensive
            },
            artworkURL: { [self] id in
                let hold = lock.withLock { () -> Bool in lookups += 1; return holdLookups }
                if hold { await withCheckedContinuation { c in lock.withLock { heldLookups.append(c) } } }
                return lock.withLock { lookupsReturned += 1; return storedArtwork[id] }
            },
            storeArtwork: { [self] id, url in
                lock.withLock { if storedArtwork[id] == nil { storedArtwork[id] = url; storedOrder.append(id) } }
            }
        )
    }
}

struct SeriesHosted: HostedWindowOwner {
    var retainedUntilTeardown: [AnyObject] { [container, store] }
    let navigator: SeriesNavigator
    let window: UIWindow
    let sink: DetailVersionSink
    let probe: SeriesVersionProbe
    let model: ParentalControlModel
    let store: DetailMetadataStore
    let generation: DetailCatalogGeneration
    let container: ModelContainer
}

/// Die gemeinsame Welt der gehosteten Serien-Tests: eine Xtream-Quelle, Serien „a“, „b“, „c“ derselben Titelgruppe.
@MainActor protocol SeriesVersionWorld: DetailVersionWorld {}

@MainActor extension SeriesVersionWorld {
    func seriesRow(_ id: String, tmdb: [String: Int] = [:]) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: "Serie \(id)", groupTitle: id == "a" ? "DE | Serien" : "EN | Series \(id)", kind: .series,
            sourceID: sourceSnapshot.id, providerTMDBID: tmdb[id]
        )
    }

    func seriesDeck(_ ids: [String], entry: String, tmdb: [String: Int] = [:]) -> TitleVersionDeckResult {
        .deck(TitleVersionDeck(
            entry: .series(sourceID: sourceSnapshot.id, streamID: entry),
            scope: TitleVersionLookup.Scope(sourceID: sourceSnapshot.id, kind: .series, titleKey: "t:1"),
            generation: nil, versions: ids.map { seriesRow($0, tmdb: tmdb) }
        ))
    }

    func provideSeries(_ reader: DetailVersionDeckReader, ids: [String], tmdb: [String: Int] = [:]) {
        for entry in ids { reader.set(seriesDeck(ids, entry: entry, tmdb: tmdb), for: entry) }
    }

    /// Folgenliste: Folgen-Kennung `base + staffel * 10 + nummer`; `seasons` bildet Staffel auf die Zahl der Folgen ab.
    func seriesInfo(base: Int, seasons: [Int: Int], tmdbID: Int? = nil) -> XtreamSeriesInfo {
        var episodes: [Int: [XtreamEpisode]] = [:]
        for (season, count) in seasons {
            episodes[season] = (1...max(count, 1)).filter { $0 <= count }.map {
                XtreamEpisode(
                    id: base + season * 10 + $0, episodeNum: $0, title: "Folge \($0)", containerExtension: "mp4", season: season
                )
            }
        }
        return XtreamSeriesInfo(
            info: XtreamSeriesDetail(
                name: "Serie", cover: nil, plot: nil, cast: nil, genre: nil, categoryID: nil, tmdbID: tmdbID, rating: nil,
                releaseDate: tmdbID == nil ? nil : "2008-01-20", backdropPath: []
            ),
            seasons: nil, episodesBySeasonNumber: episodes
        )
    }

    func hostSeries(
        entry: String = "a", reader: DetailVersionDeckReader, script: SeriesLoadScript, model: ParentalControlModel? = nil,
        override: ParentalGateResolveOverride? = nil, mode: DetailVersionVisit? = nil, preferred: String? = nil,
        access: SeriesAccessCounter? = nil, generation: DetailCatalogGeneration = DetailCatalogGeneration(),
        size: DynamicTypeSize = .large, downloads: DownloadUIController? = nil, mdblist: MDBListService? = nil,
        tmdb: (@Sendable () -> TMDBAccess?)? = nil, startChoice: StartChoiceProbe? = nil, frameHeight: CGFloat = 852,
        existingContainer: ModelContainer? = nil,
        seed: @escaping (ModelContainer, DetailMetadataStore) throws -> Void = { _, _ in }
    ) throws -> SeriesHosted {
        let frame = CGSize(width: 393, height: frameHeight)
        let container = try existingContainer ?? ModelContainerFactory.makeInMemoryContainer()
        let store = DetailMetadataStore(catalogGeneration: generation)
        try seed(container, store)
        let model = model ?? ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let probe = SeriesVersionProbe()
        let sink = DetailVersionSink()
        let navigator = SeriesNavigator(snapshot: seriesRow(entry))
        let accessFactory: @Sendable () -> TMDBAccess? = tmdb ?? { access?.hit(); return nil }
        let root = NavigationStack {
            SeriesEntryHost(
                navigator: navigator, source: sourceSnapshot, preferred: preferred, reader: reader, access: accessFactory,
                loading: script.loading, mode: mode ?? DetailVersionVisit.series(gateOpen: true, userEnabled: true, isXtream: true),
                probe: probe
            )
        }
            .environment(\.downloadUIController, downloads ?? .live(lockBox: model.snapshotBox))
            .environment(\.mdblistService, mdblist)
            .environment(model)
            .environment(\.parentalGateResolveOverride, override)
            .environment(\.dynamicTypeSize, size)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(store)
            .environment(\.startChoiceProbe, startChoice)
            .modelContainer(container)
            .frame(width: frame.width, height: frame.height)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        let window = UIWindow(frame: CGRect(origin: .zero, size: frame))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return SeriesHosted(
            navigator: navigator, window: window, sink: sink, probe: probe, model: model, store: store,
            generation: generation, container: container
        )
    }

    /// Wartet auf eine Bedingung bis zu `seconds` Sekunden — für Schritte, die im vollen Lauf unter Last länger brauchen.
    func settleLong(_ seconds: Double = 12, until condition: () -> Bool) async {
        for _ in 0..<Int(seconds * 20) {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
    }

    func shownSeries(_ hosted: SeriesHosted) -> String? {
        hosted.probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id
    }

    func page(_ hosted: SeriesHosted) -> SeriesVersionProbe.Page? { hosted.probe.pages.last }

    func pick(_ hosted: SeriesHosted, _ streamID: String, frame: Int = -1) throws -> () -> Void {
        let frames = hosted.probe.frames.filter { $0.presentation != nil }
        let index = frame >= 0 ? frame : frames.count - 1
        let target = try #require(frames.indices.contains(index) ? frames[index] : nil)
        let token = try #require(target.presentation).token
        return { target.choose(DetailVersionChoice(streamID: streamID, token: token)) }
    }

    func sessionKey(_ id: String) -> DetailSessionKey {
        DetailSessionKey(
            sourceID: sourceSnapshot.id, itemID: id,
            policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(keyGeneration: 0, contentLanguage: .current)
        )
    }

    func progressRow(_ container: ModelContainer, stream: Int, position: Double = 600, finished: Bool = false) throws {
        container.mainContext.insert(WatchProgress(
            streamID: String(stream), sourceID: sourceSnapshot.id, kind: .series, positionSeconds: position,
            durationSeconds: 1_800, finished: finished
        ))
        try container.mainContext.save()
    }
}
#endif
