import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVDownloads
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Der Verzeichnis-Deck-Leser der gehosteten M3U-Tests (B-908 P4c-2): zählt Aufrufe (nach `seriesKey` des Einstiegs),
/// liefert je Einstieg ein festes Ergebnis und kann die nächsten Aufrufe anhalten oder werfen lassen.
final class DirectoryDeckReader: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var results: [String: SeriesDirectoryDeckResult] = [:]
    private var holdCount = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    private var failing = false

    struct ReadFailure: Error {}

    var calls: [String] { lock.withLock { recorded } }
    func set(_ result: SeriesDirectoryDeckResult, for entry: SeriesDirectoryRef) {
        lock.withLock { results[DetailDirectoryVisit.menuID(entry)] = result }
    }
    func holdNext(_ count: Int) { lock.withLock { holdCount = count } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func read(_ entry: SeriesDirectoryRef) async throws -> SeriesDirectoryDeckResult {
        // swiftlint:disable:next large_tuple
        let (result, hold, fail) = lock.withLock { () -> (SeriesDirectoryDeckResult, Bool, Bool) in
            recorded.append(entry.seriesKey)
            let hold = holdCount > 0
            if hold { holdCount -= 1 }
            return (results[DetailDirectoryVisit.menuID(entry)] ?? .ungrouped, hold, failing)
        }
        if hold { await withCheckedContinuation { continuation in lock.withLock { held.append(continuation) } } }
        if fail { throw ReadFailure() }
        return result
    }
}

/// Die Ladenaht der gehosteten M3U-Tests: liefert je Verzeichniszeile eine feste Folgenliste, zählt Aufrufe, kann
/// Antworten je Zeile anhalten und den Fortschrittsabruf anhalten (auch einzeln, in der Reihenfolge des Anhaltens).
final class M3ULoadScript: @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [String: [CachedChannelSnapshot]] = [:]
    private var holdKeys: Set<String> = []
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var recorded: [String] = []
    private var holdProgress = false
    private var holdNextProgress = 0
    private var heldProgress: [CheckedContinuation<Void, Never>] = []
    private var progressCalls = 0
    private var progressReturned = 0

    var calls: [String] { lock.withLock { recorded } }
    var progressCallCount: Int { lock.withLock { progressCalls } }
    /// Zahl der Fortschrittsabrufe, die ihr Ergebnis bereits an die Seite zurückgegeben haben (nach der Freigabe).
    var progressReturns: Int { lock.withLock { progressReturned } }
    var heldProgressCount: Int { lock.withLock { heldProgress.count } }
    func set(_ episodes: [CachedChannelSnapshot], for ref: SeriesDirectoryRef) {
        lock.withLock { lists[DetailDirectoryVisit.menuID(ref)] = episodes }
    }
    func hold(_ ref: SeriesDirectoryRef, _ on: Bool) {
        let key = DetailDirectoryVisit.menuID(ref)
        lock.withLock { if on { holdKeys.insert(key) } else { holdKeys.remove(key) } }
    }
    func holdProgress(_ on: Bool) { lock.withLock { holdProgress = on } }
    func holdNextProgress(_ count: Int) { lock.withLock { holdNextProgress = count } }

    func release(_ ref: SeriesDirectoryRef) {
        let key = DetailDirectoryVisit.menuID(ref)
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holdKeys.remove(key)
            defer { held[key] = [] }
            return held[key] ?? []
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

    func releaseProgress(call index: Int) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard heldProgress.indices.contains(index) else { return nil }
            return heldProgress.remove(at: index)
        }
        waiting?.resume()
    }

    var loading: M3USeriesDetailLoading {
        M3USeriesDetailLoading(
            loadEpisodes: { [self] _, sourceID, seriesKey, group in
                let key = DetailDirectoryVisit.menuID(SeriesDirectoryRef(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey))
                let (list, hold) = lock.withLock { () -> ([CachedChannelSnapshot], Bool) in
                    recorded.append(seriesKey)
                    return (lists[key] ?? [], holdKeys.contains(key))
                }
                if hold { await withCheckedContinuation { c in lock.withLock { held[key, default: []].append(c) } } }
                return list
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

/// Der Navigationsstand eines Hosts: Er lässt die Hülle für einen anderen Einstieg wiederverwenden (HS13).
@Observable @MainActor final class M3UNavigator {
    var series: CachedSeriesSnapshot
    init(series: CachedSeriesSnapshot) { self.series = series }
}

struct M3UEntryHost: View {
    let navigator: M3UNavigator
    let source: SourceSnapshot
    let preferred: String?
    let reader: DirectoryDeckReader
    let access: @Sendable () -> TMDBAccess?
    let loading: M3USeriesDetailLoading
    let mode: DetailDirectoryVisit
    let probe: M3UVersionProbe

    var body: some View {
        M3USeriesDetailEntry(
            series: navigator.series, source: source, preferredEpisodeStreamID: preferred,
            readDeck: { [reader] _, ref, _, _, _ in try await reader.read(ref) },
            makeTMDBAccess: access, loading: loading, visit: mode, probe: probe
        )
    }
}

struct M3UHosted: HostedWindowOwner {
    var retainedUntilTeardown: [AnyObject] { [container, store] }
    let navigator: M3UNavigator
    let window: UIWindow
    let sink: DetailVersionSink
    let probe: M3UVersionProbe
    let model: ParentalControlModel
    let store: DetailMetadataStore
    let container: ModelContainer
    let artwork: ArtworkLoaderProvider
}

/// Die gemeinsame Welt der gehosteten M3U-Tests: eine M3U-Quelle, Verzeichniszeilen „a“, „b“, „c“ derselben Titelgruppe,
/// jede in einer eigenen Gruppe. Folgen sind lokale Kanalzeilen; Fortschritt hängt an der Stream-Adresse.
@MainActor protocol M3UVersionWorld: DetailVersionWorld {}

@MainActor extension M3UVersionWorld {
    var group: (String) -> String { { $0 == "a" ? "DE | Serien" : "EN | Serien \($0)" } }

    func dirRow(_ key: String) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: sourceSnapshot.id, groupTitle: group(key), seriesKey: key, displayTitle: "Serie \(key)", logoURL: nil,
            episodeCount: 5, titleKey: "n:serie|2020"
        )
    }

    func dirRef(_ key: String) -> SeriesDirectoryRef { SeriesDirectoryRef(dirRow(key))! }

    func directoryDeck(_ keys: [String], entry: String) -> SeriesDirectoryDeckResult {
        .deck(SeriesDirectoryDeck(entry: dirRef(entry), titleKey: "n:serie|2020", generation: nil, versions: keys.map(dirRow)))
    }

    func provideDirectory(_ reader: DirectoryDeckReader, keys: [String]) {
        for entry in keys { reader.set(directoryDeck(keys, entry: entry), for: dirRef(entry)) }
    }

    /// Folgen: Stream-Adresse `key-staffel-nummer` (oder, mit `sharedAddresses`, `sS-eN` für alle Fassungen gleich);
    /// `seasons` bildet Staffel auf die Zahl der Folgen ab; Staffel 0 heißt „ohne Nummern“.
    func episodes(_ key: String, seasons: [Int: Int], sharedAddresses: Bool = false) -> [CachedChannelSnapshot] {
        seasons.keys.sorted().flatMap { season in
            (1...max(seasons[season] ?? 1, 1)).map { number in
                CachedChannelSnapshot(
                    streamID: sharedAddresses ? "s\(season)e\(number)" : "\(key)-\(season)-\(number)", name: "Folge \(number)",
                    groupTitle: group(key), kind: .series, sourceID: sourceSnapshot.id, seriesKey: key,
                    seasonNumber: season == 0 ? nil : season, episodeNumber: season == 0 ? nil : number
                )
            }
        }
    }

    func hostM3U(
        entry: String = "a", reader: DirectoryDeckReader, script: M3ULoadScript, model: ParentalControlModel? = nil,
        override: ParentalGateResolveOverride? = nil, mode: DetailDirectoryVisit? = nil, preferred: String? = nil,
        access: SeriesAccessCounter? = nil, size: DynamicTypeSize = .large, downloads: DownloadUIController? = nil,
        tmdb: (@Sendable () -> TMDBAccess?)? = nil, seed: @escaping (ModelContainer) throws -> Void = { _ in },
        startChoice: StartChoiceProbe? = nil, frameHeight: CGFloat = 852
    ) throws -> M3UHosted {
        let frame = CGSize(width: 393, height: frameHeight)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = DetailMetadataStore(catalogGeneration: DetailCatalogGeneration())
        try seed(container)
        let model = model ?? ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let probe = M3UVersionProbe()
        let artwork = ArtworkLoaderProvider(container: container)
        let sink = DetailVersionSink()
        let navigator = M3UNavigator(series: dirRow(entry))
        let accessFactory: @Sendable () -> TMDBAccess? = tmdb ?? { access?.hit(); return nil }
        let root = NavigationStack {
            M3UEntryHost(
                navigator: navigator, source: sourceSnapshot, preferred: preferred, reader: reader, access: accessFactory,
                loading: script.loading,
                mode: mode ?? DetailDirectoryVisit(gateOpen: true, userEnabled: true, isM3U: true, platformAllows: true),
                probe: probe
            )
        }
            .environment(\.downloadUIController, downloads ?? .live(lockBox: model.snapshotBox))
            .environment(\.mdblistService, nil)
            .environment(model)
            .environment(\.parentalGateResolveOverride, override)
            .environment(\.dynamicTypeSize, size)
            .environment(\.startChoiceProbe, startChoice)
            .environment(artwork)
            .environment(store)
            .modelContainer(container)
            .frame(width: frame.width, height: frame.height)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        let window = UIWindow(frame: CGRect(origin: .zero, size: frame))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return M3UHosted(
            navigator: navigator, window: window, sink: sink, probe: probe, model: model, store: store, container: container,
            artwork: artwork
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

    func shownM3U(_ hosted: M3UHosted) -> String? {
        hosted.probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id
    }

    func menuID(_ key: String) -> String { DetailDirectoryVisit.menuID(dirRef(key)) }
    func page(_ hosted: M3UHosted) -> M3UVersionProbe.Page? { hosted.probe.pages.last }
    func shownKey(_ hosted: M3UHosted) -> String? { page(hosted)?.series?.seriesKey }

    /// Ein Tipp-Weg einer Darstellung (Vorgabe: der jüngsten; `frame` zählt die Darstellungen ohne „keine“).
    func pick(_ hosted: M3UHosted, _ key: String, frame: Int = -1) throws -> () -> Void {
        let frames = hosted.probe.frames.filter { $0.presentation != nil }
        let index = frame >= 0 ? frame : frames.count - 1
        let target = try #require(frames.indices.contains(index) ? frames[index] : nil)
        let token = try #require(target.presentation).token
        let id = menuID(key)
        return { target.choose(DetailVersionChoice(streamID: id, token: token)) }
    }

    func progressRow(_ container: ModelContainer, address: String, position: Double = 600, finished: Bool = false) throws {
        container.mainContext.insert(WatchProgress(
            streamID: address, sourceID: sourceSnapshot.id, kind: .series, positionSeconds: position,
            durationSeconds: 1_800, finished: finished
        ))
        try container.mainContext.save()
    }
}

#endif
