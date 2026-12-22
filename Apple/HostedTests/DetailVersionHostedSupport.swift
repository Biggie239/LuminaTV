import Foundation
import Observation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
@testable import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Der Deck-Leser der gehosteten Fassungswahl-Tests: zählt Aufrufe (nach Einstieg), liefert je Einstieg ein festes
/// Ergebnis (zum Zeitpunkt des Aufrufs erfasst) und kann die nächsten Aufrufe anhalten.
final class DetailVersionDeckReader: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var results: [String: TitleVersionDeckResult] = [:]
    private var holdCount = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    private var failing = false
    /// B-908 P4e-2 (W5): bildet die Sperre der Produktivleser nach — **mit dem echten Sperrstand** des Modells (`locks`): Fassungen
    /// einer gesperrten Gruppe fehlen im Deck, ist der Einstieg gesperrt, ist er ausgeschlossen.
    private var hidesRule: (@Sendable (ContentLockSnapshot, String?) -> Bool)?

    struct ReadFailure: Error {}

    private struct Plan {
        let result: TitleVersionDeckResult
        let hold: Bool
        let fail: Bool
    }

    var calls: [String] { lock.withLock { recorded } }
    func set(_ result: TitleVersionDeckResult, for entry: String) { lock.withLock { results[entry] = result } }
    func holdNext(_ count: Int) { lock.withLock { holdCount = count } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }
    func hides(_ rule: @escaping @Sendable (ContentLockSnapshot, String?) -> Bool) { lock.withLock { hidesRule = rule } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func read(_ entry: TitleEntryRef, locks: ContentLockSnapshot = .off) async throws -> TitleVersionDeckResult {
        let state = lock.withLock { () -> Plan in
            recorded.append(entry.channelStreamID ?? "")
            let hold = holdCount > 0
            if hold { holdCount -= 1 }
            return Plan(result: results[entry.channelStreamID ?? ""] ?? .ungrouped, hold: hold, fail: failing)
        }
        if state.hold {
            await withCheckedContinuation { continuation in lock.withLock { held.append(continuation) } }
        }
        if state.fail { throw ReadFailure() }
        guard let hides = lock.withLock({ hidesRule }), case .deck(let deck) = state.result else { return state.result }
        if let own = deck.versions.first(where: { $0.streamID == entry.channelStreamID }), hides(locks, own.groupTitle) {
            return .entryExcluded
        }
        return .deck(TitleVersionDeck(
            entry: deck.entry, scope: deck.scope, generation: deck.generation,
            versions: deck.versions.filter { !hides(locks, $0.groupTitle) }
        ))
    }
}

/// Der Titelstand-Leser der gehosteten Tests (B-908 P4b): zählt Aufrufe (nach Einstieg), liefert je Einstieg ein festes
/// Ergebnis (Vorgabe: `.own`) und kann die nächsten Aufrufe anhalten.
final class DetailVersionStandReader: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var results: [String: TitleStandReading] = [:]
    private var holds: [[CheckedContinuation<Void, Never>]] = []
    private var holdCount = 0

    var calls: [String] { lock.withLock { recorded } }
    func set(_ result: TitleStandReading, for entry: String) { lock.withLock { results[entry] = result } }
    func holdNext(_ count: Int) { lock.withLock { holdCount = count } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { holds = [] }
            return holds.flatMap { $0 }
        }
        waiting.forEach { $0.resume() }
    }

    func read(_ entry: TitleEntryRef) async throws -> TitleStandReading {
        let (result, hold) = lock.withLock { () -> (TitleStandReading, Bool) in
            recorded.append(entry.channelStreamID ?? "")
            let hold = holdCount > 0
            if hold { holdCount -= 1 }
            return (results[entry.channelStreamID ?? ""] ?? .own, hold)
        }
        if hold { await withCheckedContinuation { continuation in lock.withLock { holds.append([continuation]) } } }
        return result
    }
}

/// Die Ziele, die ein Tor geprüft hat.
final class DetailVersionTargetLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var values: [String] { lock.withLock { list } }
    func add(_ value: String) { lock.withLock { list.append(value) } }
}

/// Der Navigationsstand eines Hosts: Er lässt die Hülle verschwinden, wiederkehren und für einen anderen Einstieg
/// wiederverwenden.
@Observable @MainActor final class DetailVersionNavigator {
    var snapshot: CachedChannelSnapshot?
    var visit: DetailVersionVisit?
    /// B-908 P4e-2: die Szenenphase, die der Host den Seiten gibt (Hintergrund-Fall des Autostarts).
    var phase: ScenePhase = .active
    init(snapshot: CachedChannelSnapshot?, visit: DetailVersionVisit?) {
        self.snapshot = snapshot
        self.visit = visit
    }
}

struct DetailVersionEntryHost: View {
    let navigator: DetailVersionNavigator
    let source: SourceSnapshot
    let reader: DetailVersionDeckReader
    let standReader: DetailVersionStandReader
    let probe: DetailVersionProbe
    var loading: MovieDetailLoading = .live
    /// Die Basisseite ohne Hülle (B-908 P4d-1): derselbe `MovieDetailScreen`-Aufruf wie vor der Fassungswahl.
    var direct = false

    var body: some View {
        page.environment(\.scenePhase, navigator.phase)
    }

    @ViewBuilder
    private var page: some View {
        if let snapshot = navigator.snapshot, direct {
            MovieDetailScreen(
                item: PlayableItem(channelSnapshot: snapshot, title: snapshot.name), fallbackLogoURL: snapshot.logoURL,
                source: source, listTMDBID: snapshot.providerTMDBID, loading: loading
            )
        } else if let snapshot = navigator.snapshot {
            MovieDetailEntry(
                snapshot: snapshot, source: source, readDeck: { [reader] _, entry, locks, _ in try await reader.read(entry, locks: locks) },
                readStand: { [standReader] _, entry, _, _ in try await standReader.read(entry) },
                loading: loading, visit: navigator.visit, probe: probe
            )
        }
    }
}

final class DetailVersionSink { var frames: [String: CGRect] = [:] }

struct DetailVersionHosted: HostedWindowOwner {
    let window: UIWindow
    let container: ModelContainer
    var retainedUntilTeardown: [AnyObject] { [container] }
    let sink: DetailVersionSink
    let navigator: DetailVersionNavigator
    let probe: DetailVersionProbe
    let model: ParentalControlModel
    let standReader: DetailVersionStandReader
}

struct DetailVersionAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

extension ParentalControlModel {
    /// Richtet die PIN über den echten Weg ein (zweimal eingeben) — wie in den Jugendschutz-Tests.
    func setUpPINForVersionTests(_ digits: String) async -> ParentalSetupOutcome {
        guard let pin = ParentalPIN(digits), await beginNewPIN(pin, purpose: .setUp) == .ready else {
            return .notAllowed
        }
        return await confirmNewPIN(pin)
    }
}

/// Die gemeinsame Welt der gehosteten Fassungswahl-Tests (Muster `DeckTestWorld`).
@MainActor protocol DetailVersionWorld {
    var sourceSnapshot: SourceSnapshot { get }
}

@MainActor extension DetailVersionWorld {
    func row(_ id: String) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: "Film \(id)", groupTitle: id == "a" ? "DE | Filme" : "EN | Movies \(id)", kind: .vod,
            sourceID: sourceSnapshot.id
        )
    }

    /// Das Deck der Gruppe, gelesen für `entry`.
    func deck(_ ids: [String], entry: String) -> TitleVersionDeckResult {
        .deck(TitleVersionDeck(
            entry: .film(sourceID: sourceSnapshot.id, streamID: entry),
            scope: TitleVersionLookup.Scope(sourceID: sourceSnapshot.id, kind: .vod, titleKey: "t:1"),
            generation: nil, versions: ids.map(row)
        ))
    }

    /// Der Leser antwortet für jeden Einstieg der Gruppe mit demselben Deck.
    func provide(_ reader: DetailVersionDeckReader, ids: [String]) {
        for entry in ids { reader.set(deck(ids, entry: entry), for: entry) }
    }

    func host(
        reader: DetailVersionDeckReader, entry: String = "a",
        visit: DetailVersionVisit? = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true),
        model: ParentalControlModel? = nil, override: ParentalGateResolveOverride? = nil,
        standReader: DetailVersionStandReader = DetailVersionStandReader(), typeSize: DynamicTypeSize = .large,
        loading: MovieDetailLoading = .live, direct: Bool = false, remember: VersionRemember? = nil, attachScene: Bool = false,
        seed: (ModelContainer) throws -> Void = { _ in }
    ) throws -> DetailVersionHosted {
        let size = CGSize(width: 393, height: 852)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seed(container)
        let model = model ?? ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let navigator = DetailVersionNavigator(snapshot: row(entry), visit: visit)
        let probe = DetailVersionProbe()
        probe.remember = remember
        var loading = loading
        loading.probe = probe
        let sink = DetailVersionSink()
        let root = NavigationStack {
            DetailVersionEntryHost(
                navigator: navigator, source: sourceSnapshot, reader: reader, standReader: standReader, probe: probe,
                loading: loading, direct: direct
            )
        }
            .environment(model)
            .environment(PiPPlaybackHolder())
            .environment(AppPlaybackEngineFactory())
            .environment(\.parentalGateResolveOverride, override)
            .environment(\.dynamicTypeSize, typeSize)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore(catalogGeneration: DetailCatalogGeneration()))
            .modelContainer(container)
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        // Nur auf Wunsch (B-908 P4e-2): Ein nativer Dialog oder Cover braucht ein Fenster in der Szene der App. Fehlt die
        // Szene, bricht der Aufbau ab (B-951): Ohne sie liefe der Test still im fensterlosen Kontext weiter.
        if attachScene {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            window.windowScene = try #require(scene, "attachScene verlangt eine UIWindowScene der App")
        }
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return DetailVersionHosted(
            window: window, container: container, sink: sink, navigator: navigator, probe: probe, model: model, standReader: standReader
        )
    }

    /// Wartet auf `condition` (höchstens 3 s) oder, ohne Bedingung, 0,8 s: genug für die Rückläufe der Seite, kurz
    /// genug für die Laufzeit des gehosteten Ziels (Deckel 480 s).
    func settle(until condition: (() -> Bool)? = nil) async {
        for _ in 0..<(condition == nil ? 16 : 60) {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
            if let condition, condition() { return }
        }
    }

    /// Wartet, bis die zuerst geöffnete Fassung ihre eine TMDB-Suche gestellt hat. Kommt sie erst nach dem Wechsel,
    /// hielte ein Tor am Transport sie an und der Test nähme sie für die Anfrage der neuen Fassung (HS17).
    func afterFirstSearch<Hosted>(_ hosted: Hosted, _ fake: TMDBHostedFake) async -> Hosted {
        for _ in 0..<4 where fake.requestCount == 0 { await settle { fake.requestCount > 0 } }
        #expect(fake.paths == ["/3/search/tv"], "die erste Fassung hat genau ihre Suche gestellt")
        return hosted
    }

    /// Setzt den Debug-Öffner für die Dauer des Tests (`nil` = nicht gesetzt, dann gilt der Build-Wert). Ein Test, der ein geschlossenes
    /// Tor voraussetzt, übergibt `false` (P7-5a): Er hängt nicht am Build-Wert. `write` bindet zusätzlich das Schreib-Tor
    /// („Nein“ gilt immer); `nil` lässt es unberührt.
    func withDebugGate<T>(_ open: Bool?, write: Bool? = nil, _ body: () async throws -> T) async rethrows -> T {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        let previousWrite = TitleGroupingReleaseGate.debugWriteRawValue
        defer {
            TitleGroupingReadGate.setDebugOverride(previous)
            if write != nil { TitleGroupingReleaseGate.setDebugWriteOverride(previousWrite) }
        }
        TitleGroupingReadGate.setDebugOverride(open)
        if let write { TitleGroupingReleaseGate.setDebugWriteOverride(write) }
        return try await body()
    }

    /// Die gewählte Fassung der jüngsten Darstellung.
    func shownID(_ hosted: DetailVersionHosted) -> String? {
        hosted.probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id
    }

    /// Ein Tipp samt dem Weg einer Darstellung (Vorgabe: der jüngsten; `frame` zählt die Darstellungen ohne „keine“).
    func choice(
        _ hosted: DetailVersionHosted, _ streamID: String, frame: Int = -1
    ) -> (DetailVersionChoice, (DetailVersionChoice) -> Void)? {
        let frames = hosted.probe.frames.filter { $0.presentation != nil }
        let index = frame >= 0 ? frame : frames.count - 1
        guard frames.indices.contains(index), let presentation = frames[index].presentation else { return nil }
        return (DetailVersionChoice(streamID: streamID, token: presentation.token), frames[index].choose)
    }

    func newSourceSnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }
}
#endif
