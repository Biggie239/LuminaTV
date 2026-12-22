#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Eine Quittung, auf die mehrere Fäden warten können (Rundruf). Die Frist ist nur der Notausgang gegen einen
/// hängenden Lauf, nie der Beweis: `wait()` liefert dann `false`, und der Test scheitert.
final class FavoriteTestLatch: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }

    @discardableResult
    func wait(timeout: TimeInterval = 10) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while !isOpen {
            if !condition.wait(until: deadline) { return false }
        }
        return true
    }
}

/// Ein Zähler und Ereignisprotokoll, von jedem Faden aus beschreibbar.
final class FavoriteTestLog: Sendable {
    private let events = Mutex<[String]>([])
    func add(_ event: String) { events.withLock { $0.append(event) } }
    var all: [String] { events.withLock { $0 } }
}

/// Veröffentlicht einen Sperrstand auf dem Hauptakteur — von jedem Faden aus, auch vom Hauptfaden selbst.
/// **Blockiert** den Aufrufer, bis `store` zurückkehrt (bei einem angemeldeten Abschnitt also erst nach dessen Ende,
/// deshalb dafür `storeOnMainLater`).
func storeOnMain(_ box: ContentLockSnapshotBox, _ snapshot: ContentLockSnapshot) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { box.store(snapshot) }
    } else {
        DispatchQueue.main.sync { MainActor.assumeIsolated { box.store(snapshot) } }
    }
}

/// Wie `storeOnMain`, aber ohne zu warten: für Aufrufer **im angemeldeten Abschnitt**, die danach auf „steht an“ warten.
func storeOnMainLater(_ box: ContentLockSnapshotBox, _ snapshot: ContentLockSnapshot) {
    DispatchQueue.main.async { MainActor.assumeIsolated { box.store(snapshot) } }
}

/// Die Ankerform der Bühne (B-908 P5b-3a, Plan §29.23.5): Film und Xtream-Serie tragen einen Stream-Anker, die M3U-Serie
/// einen Verzeichnis-Anker. In den Namen der Tests steht „X“ für die Xtream-Serie und „M“ für die M3U-Serie.
enum TitleForm: Sendable, CustomTestStringConvertible, CaseIterable {
    case film, xtream, directory

    /// Die beiden Serienformen, in denen die Serien-Suiten laufen.
    static let series: [TitleForm] = [.xtream, .directory]

    var testDescription: String {
        switch self {
        case .film: "Film"
        case .xtream: "X"
        case .directory: "M"
        }
    }

    var kind: ChannelKind { self == .film ? .vod : .series }
}

/// Die gemeinsame Bühne des Titel-Favoriten (B-908 P5b-2a, Plan §29.17.7 und §29.21.8): eine Quelle mit gestempeltem
/// Katalog (Kennung `t:603`, Fassungen „11“ und „12“), eine Sperrkiste, Runden und eine eigene Reset-Sperre. Die Form
/// (`TitleForm`, P5b-3a) wählt den Katalog: Film (Art `.vod`, Gruppe „Frei“), Xtream-Serie (Art `.series`, Gruppe „Frei“)
/// oder M3U-Serie (Verzeichnis, Serienschlüssel „serie“, je Fassung die Gruppe „G11“, „G12“).
/// **Alle Titel und Kennungen sind erfunden.**
struct FavoriteBed: Sendable {
    let container: ModelContainer
    let source: UUID
    let generation = UUID()
    let key = "t:603"
    let quiesce: ActivityQuiesce
    let box: ContentLockSnapshotBox
    let rounds = TitleFavoriteRounds()
    let form: TitleForm

    init(
        container: ModelContainer? = nil, source: UUID = UUID(), versions: [String] = ["11", "12"],
        lock: ContentLockSnapshot = .off, box sharedBox: ContentLockSnapshotBox? = nil, withSource: Bool = true,
        quiesce: ActivityQuiesce = ActivityQuiesce(), form: TitleForm = .film
    ) throws {
        self.form = form
        self.quiesce = quiesce
        let container = try container ?? ModelContainerFactory.makeInMemoryContainer()
        self.container = container
        self.source = source
        box = sharedBox ?? ContentLockSnapshotBox(lock)
        let context = ModelContext(container)
        if withSource {
            let row = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
            row.id = source
            context.insert(row)
        }
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        switch form {
        case .film: meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        case .xtream: meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        case .directory: meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        }
        context.insert(meta)
        try context.save()
        for id in versions { try channel(id) }
    }

    /// Ein Sperrstand mit gesperrten Streams und Kategorien (Film-Art) dieser Quelle.
    static func locked(streams: [String] = [], groups: [String] = [], source: UUID) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: false,
            lockedGroups: Set(groups.map { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: $0) }),
            lockedChannels: Set(streams.map { LockedChannelKey(sourceID: source, kind: .vod, streamID: $0) })
        )!)
    }

    // MARK: Katalog und Nutzerdaten

    /// Eine Katalogzeile der Fassung `id`. Gruppe: Film und Xtream „Frei“, Verzeichnis „G<id>“ (die Fassung ist dort die
    /// Gruppe, der Serienschlüssel ist für alle gleich).
    func channel(_ id: String, group: String? = nil, key: String? = nil) throws {
        let context = ModelContext(container)
        switch form {
        case .film, .xtream:
            context.insert(CachedChannel(
                streamID: id, name: "Titel", groupTitle: group ?? "Frei", kind: form.kind, sourceID: source,
                generation: generation, titleKey: key ?? self.key
            ))
        case .directory:
            context.insert(CachedSeries(
                sourceID: source, groupTitle: group ?? Self.group(of: id), seriesKey: Self.directoryKey,
                displayTitle: "Serie", importOrder: Int(id) ?? 0, generation: generation, titleKey: key ?? self.key
            ))
        }
        try context.save()
    }

    func hide(_ group: String) throws {
        let context = ModelContext(container)
        context.insert(HiddenGroup(sourceID: source, kind: form.kind, groupTitle: group))
        try context.save()
    }

    func rekey(_ id: String, to newKey: String) throws {
        let context = ModelContext(container)
        switch form {
        case .film, .xtream:
            for row in try context.fetch(FetchDescriptor<CachedChannel>()) where row.streamID == id { row.titleKey = newKey }
        case .directory:
            let group = Self.group(of: id)
            for row in try context.fetch(FetchDescriptor<CachedSeries>()) where row.groupTitle == group { row.titleKey = newKey }
        }
        try context.save()
    }

    // MARK: Ankerform (P5b-3a)

    /// Der Serienschlüssel aller Verzeichnisfassungen dieser Bühne.
    static let directoryKey = "serie"

    /// Die Gruppe der Verzeichnisfassung `id`.
    static func group(of id: String) -> String { "G\(id)" }

    /// Der Ursprung einer Fassung in der Form der Bühne.
    func origin(_ id: String) -> TitleEntryRef {
        switch form {
        case .film: .film(sourceID: source, streamID: id)
        case .xtream: .series(sourceID: source, streamID: id)
        case .directory:
            .directory(SeriesDirectoryRef(sourceID: source, groupTitle: Self.group(of: id), seriesKey: Self.directoryKey))
        }
    }

    /// Eine Favoritenzeile, wie sie die Form für die Fassung `id` als Anker trägt (Kennung nur über den Trichter).
    @discardableResult
    func anchor(_ id: String, key: String? = nil, group: String? = nil, source: UUID? = nil) throws -> UUID {
        switch form {
        case .film: try favorite(id, key: key, source: source)
        case .xtream: try favorite(id, key: key, kind: .series, source: source)
        case .directory:
            try favorite("", key: key, kind: .series, source: source, seriesKey: Self.directoryKey, group: group ?? Self.group(of: id))
        }
    }

    /// Die Fassungen der Anker aller Favoritenzeilen, sortiert (Verzeichnis: aus der Gruppe „G<id>“).
    func anchors() throws -> [String] {
        try rows().map { row in
            row.channelStreamID.isEmpty ? String((row.seriesGroupTitle ?? "").dropFirst()) : row.channelStreamID
        }.sorted()
    }

    /// Ein Sperrstand, der die Fassungen `versions` sperrt: Film und Xtream über die Stream-Kennung, das Verzeichnis über
    /// die Gruppe der Fassung.
    static func locked(versions: [String], form: TitleForm, source: UUID) -> ContentLockSnapshot {
        switch form {
        case .film:
            return locked(streams: versions, source: source)
        case .xtream:
            return .enforced(ContentLockList(
                locksRecognizedAdult: false, lockedGroups: [],
                lockedChannels: Set(versions.map { LockedChannelKey(sourceID: source, kind: .series, streamID: $0) })
            )!)
        case .directory:
            return .enforced(ContentLockList(
                locksRecognizedAdult: false,
                lockedGroups: Set(versions.map { HiddenGroupKey(sourceID: source, kind: .series, groupTitle: group(of: $0)) }),
                lockedChannels: []
            )!)
        }
    }

    /// Eine Favoritenzeile; die Kennung setzt nur der Trichter (bei geöffnetem Gate).
    @discardableResult
    func favorite(
        _ id: String, key: String? = nil, kind: ChannelKind = .vod, source: UUID? = nil, seriesKey: String? = nil,
        group: String? = nil
    ) throws -> UUID {
        let context = ModelContext(container)
        let row = FavoriteChannel(
            channelStreamID: id, sourceID: source ?? self.source, kind: kind, seriesKey: seriesKey, seriesGroupTitle: group
        )
        if let key { TitleGroupingReleaseGate.$testOverride.withValue(true) { _ = SyncedTitleFields.fill(row, titleKey: key) } }
        context.insert(row)
        try context.save()
        return row.id
    }

    /// Alle Favoritenzeilen, nach Stream-Kennung und Kennung geordnet.
    func rows() throws -> [FavoriteChannel] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>())
            .sorted { ($0.channelStreamID, $0.titleKey ?? "") < ($1.channelStreamID, $1.titleKey ?? "") }
    }

    /// Die Zeilen als Werte (zum bitgleichen Vergleichen).
    func snapshot() throws -> [RowValue] { try rows().map(RowValue.init) }

    struct RowValue: Equatable, Sendable {
        let id: UUID
        let stream: String
        let source: UUID?
        let kind: ChannelKind
        let key: String?
        let seriesKey: String?
        let group: String?
        let migratedFrom: String?
        let addedAt: Date

        init(_ row: FavoriteChannel) {
            id = row.id
            stream = row.channelStreamID
            source = row.sourceID
            kind = row.kind
            key = row.titleKey
            seriesKey = row.seriesKey
            group = row.seriesGroupTitle
            migratedFrom = row.migratedFromStreamID
            addedAt = row.addedAt
        }
    }

    // MARK: Ausführung

    /// Führt `body` mit der Reset-Sperre dieser Bühne und offenem Schreib-Gate aus (`gate: false`: Gate zu).
    func run<T: Sendable>(gate: Bool = true, _ body: @Sendable () async throws -> T) async rethrows -> T {
        try await ActivityQuiesce.$current.withValue(quiesce) {
            try await TitleGroupingReleaseGate.$testOverride.withValue(gate) { try await body() }
        }
    }

    /// Das Ticket, wie es der Tipp **jetzt** festhielte (Gate offen, Sperrstand, Epoche und Runde von jetzt).
    func ticket(
        _ intent: TitleFavoriteTicket.Intent = .on, stream: String = "11", key: String? = nil, generation: UUID?? = nil,
        rounds: TitleFavoriteRounds? = nil, box: ContentLockSnapshotBox? = nil, origin explicitOrigin: TitleEntryRef? = nil
    ) -> TitleFavoriteTicket {
        let rounds = rounds ?? self.rounds
        let box = box ?? self.box
        return TitleFavoriteTicket(
            origin: explicitOrigin ?? origin(stream), titleKey: key ?? self.key, deckGeneration: generation ?? self.generation,
            intent: intent, lockBox: box, lockRevision: box.reading.revision,
            gateGeneration: TitleGroupingReleaseGate.snapshot.generation, resetEpoch: ActivityQuiesce.current.epoch,
            rounds: rounds, round: rounds.begin(),
            userGeneration: TitleGroupingUserSetting.generation
        )
    }

    /// Ein Tipp mit frischem Repository (wie die App je Tipp) und optionaler Prüfnaht.
    @discardableResult
    func set(
        _ ticket: TitleFavoriteTicket, probe: FavoriteRepository.TitleFavoriteProbe? = nil, gate: Bool = true,
        repository: FavoriteRepository? = nil
    ) async throws -> TitleFavoriteOutcome {
        let repository = repository ?? FavoriteRepository.make(modelContainer: container)
        return try await run(gate: gate) {
            try await FavoriteRepository.TitleFavoriteProbe.$current.withValue(probe) {
                try await repository.setTitleFavorite(ticket)
            }
        }
    }

    /// Ticket und Tipp in einem (Ticket unter offenem Gate und der Reset-Sperre dieser Bühne).
    @discardableResult
    func tap(
        _ intent: TitleFavoriteTicket.Intent = .on, stream: String = "11", probe: FavoriteRepository.TitleFavoriteProbe? = nil
    ) async throws -> TitleFavoriteOutcome {
        let made = await run { ticket(intent, stream: stream) }
        return try await set(made, probe: probe)
    }
}

extension FavoriteBed {
    /// Das gelesene Deck dieser Bühne in der Form ihrer Seite (für die reine Regel), unter offenem Lese-Tor.
    func favoriteDeck(entry: String = "11", locks: ContentLockSnapshot = .off) async throws -> TitleFavoriteDeck {
        switch form {
        case .film, .xtream:
            let repository = ChannelCacheRepository.make(modelContainer: container)
            let entryRef = origin(entry)
            let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await repository.titleVersionDeck(entry: entryRef, locks: locks, userEnabled: true)
            }
            return .stream(try #require(result.deck))
        case .directory:
            let repository = ChannelCacheRepository.make(modelContainer: container)
            guard case .directory(let ref) = origin(entry) else { throw CancellationError() }
            let titleKey = key
            let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await repository.seriesDirectoryDeck(entry: ref, titleKey: titleKey, locks: locks, userEnabled: true)
            }
            return .directory(try #require(result.deck))
        }
    }

    /// Das gelesene Deck dieser Bühne (für die reine Regel), unter offenem Gate.
    func deck(entry: String = "11", locks: ContentLockSnapshot = .off) async throws -> TitleVersionDeck {
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(
                entry: .film(sourceID: source, streamID: entry), locks: locks, userEnabled: true
            )
        }
        return try #require(result.deck)
    }
}
#endif
