import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 8: Die App-Seite der Einzelsperren — Schloss-Markierung und Gruppentitel im Download-Auftrag
/// (Plan Abschnitt 7: „gehostet, wo die Logik in der App sitzt“). Die Verwaltungsliste ist mit B-906 PR E entfallen.
@Suite @MainActor struct ParentalLockingHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private let source = UUID()

    private func openModel(list: ContentLockList? = nil, locked: Bool = false) async -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if let list { store.setLockListRead(.found(list)) }
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        if let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        if locked { model.appEnteredBackground() }
        return model
    }

    private func channel(_ id: String, kind: ChannelKind = .live) -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Sender \(id)", kind: kind, sourceID: source)
    }

    // MARK: - Schloss am Sender

    @Test func lockMarkAppearsOnlyForLockedLiveChannelsInAnOpenSession() async throws {
        let key = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let model = await openModel(list: ContentLockList(lockedChannels: [key]))
        #expect(model.marksLocked(channel("7")))
        #expect(!model.marksLocked(channel("8")))
        // Filme und Serien haben keine Einzelsperre, also auch kein Schloss.
        #expect(!model.marksLocked(channel("7", kind: .vod)))
        // Gesperrte Sitzung: Der Sender ist verborgen, es gibt nichts zu markieren.
        model.appEnteredBackground()
        #expect(!model.marksLocked(channel("7")))
    }

    @Test func lockMarkNeverAppearsWithoutAPIN() async throws {
        let key = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let store = InMemoryParentalControlStore()
        store.setLockListRead(.found(ContentLockList(lockedChannels: [key])!))
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        #expect(!model.marksLocked(channel("7")))
    }

    @Test func channelLockKeyOffersOnlyLiveChannelsWithASource() {
        #expect(LockedChannelKey(offering: channel("1")) == LockedChannelKey(sourceID: source, kind: .live, streamID: "1"))
        #expect(LockedChannelKey(offering: channel("1", kind: .vod)) == nil)
        #expect(LockedChannelKey(offering: channel("1", kind: .series)) == nil)
        let withoutSource = CachedChannelSnapshot(streamID: "1", name: "x", kind: .live, sourceID: nil)
        #expect(LockedChannelKey(offering: withoutSource) == nil)
    }

    // MARK: - Gruppentitel im Download-Auftrag

    @Test func downloadSeedCarriesTheGroupTitle() throws {
        let movie = PlayableItem(
            streamID: "1", title: "Film", kind: .vod, sourceID: source, groupTitle: "Kino"
        )
        let seed = try #require(DownloadRequestSeed(item: movie))
        #expect(seed.groupTitle == "Kino")
        #expect(seed.request(allowsCellular: false).groupTitle == "Kino")
        // Eine Folge bekommt den Titel der Serien-Kategorie ausdrücklich mit.
        let episode = PlayableItem(streamID: "5", title: "Folge", kind: .series, sourceID: source, seriesTitle: "Serie")
        let episodeSeed = try #require(DownloadRequestSeed(item: episode, groupTitle: "Krimi"))
        #expect(episodeSeed.request(allowsCellular: true).groupTitle == "Krimi")
        // Ohne bekannten Titel bleibt er leer (Nutzerentscheid 5).
        #expect(try #require(DownloadRequestSeed(item: episode)).groupTitle == nil)
    }

    // MARK: - Kategorie-Kontextmenü wie die Übersicht (B-906 PR C)

    // Jede Übergabe läuft vom **gespeicherten Anbieter-Kennzeichen** (`CachedChannelGroup.adultChannelCount`,
    // Mehrheit, ohne auffälligen Namen) durch die echte Gruppenabfrage und den echten Zeilenbau bis zum
    // Menüeintrag und zur Freigabe. Geht das Kennzeichen unterwegs verloren, bleibt `isRecognized` falsch
    // und der Test scheitert. Die tvOS-Karte (`TVCategoryCardModel`) liegt nur im tvOS-Ziel; sie erhält
    // ihren `GroupLockSubject` aus `CatalogGroupRow.lockSubject(kind:)` / `LiveGroupRow.lockSubject`, die
    // hier laufen — die Karten-Verdrahtung selbst belegt der tvOS-Build.

    private static let flagged = "Abendprogramm"
    private static let plain = "Kino"

    private func groupKey(_ title: String?, _ kind: ChannelKind = .vod) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func groupContainer(
        _ rows: [(title: String?, adult: Int)], kinds: [ChannelKind] = [.vod]
    ) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        for kind in kinds {
            for row in rows {
                container.mainContext.insert(CachedChannelGroup(
                    sourceID: source, kind: kind, groupTitle: row.title, channelCount: 10,
                    adultChannelCount: row.adult
                ))
            }
        }
        try container.mainContext.save()
        return container
    }

    private func openScope() -> ContentLockScope {
        ContentLockScope(snapshot: .unlocked, marking: ContentLockList())
    }

    private func summaries(_ container: ModelContainer, _ kind: ChannelKind) async throws -> [ChannelGroupSummary] {
        try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: kind, locks: openScope()).summaries
    }

    /// Menü der erkannten Zeile: „entsperren", ein Schritt gibt frei, danach „sperren". Die Zeile ohne
    /// Kennzeichen bietet „sperren" und legt eine ausdrückliche Sperre an.
    private func assertMenu(
        flagged: GroupLockSubject?, plain: GroupLockSubject?, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let flagged = try #require(flagged, sourceLocation: sourceLocation)
        let plain = try #require(plain, sourceLocation: sourceLocation)
        let model = await openModel()
        #expect(flagged.isRecognized, sourceLocation: sourceLocation)
        #expect(!plain.isRecognized, sourceLocation: sourceLocation)
        #expect(model.groupLockEntry(flagged) == .open, sourceLocation: sourceLocation)
        #expect(await model.performGroupLock(.open, flagged), sourceLocation: sourceLocation)
        #expect(model.lockList.exemptGroups == [flagged.key], sourceLocation: sourceLocation)
        #expect(model.lockList.lockedGroups.isEmpty, sourceLocation: sourceLocation)
        #expect(model.groupLockEntry(flagged) == .close, sourceLocation: sourceLocation)
        #expect(model.groupLockEntry(plain) == .close, sourceLocation: sourceLocation)
        #expect(await model.performGroupLock(.close, plain), sourceLocation: sourceLocation)
        #expect(model.lockList.lockedGroups == [plain.key], sourceLocation: sourceLocation)
    }

    @Test func iOSCatalogTabRowsCarryTheProviderFlagToTheMenu() async throws {
        let container = try groupContainer([(Self.flagged, 8), (Self.plain, 0)])
        let rows = try await summaries(container, .vod).map { CatalogGroupRow(summary: $0) }
        try await assertMenu(
            flagged: rows.first { $0.groupTitle == Self.flagged }?.lockSubject(kind: .vod),
            plain: rows.first { $0.groupTitle == Self.plain }?.lockSubject(kind: .vod)
        )
    }

    @Test func iOSLiveTabRowsCarryTheProviderFlagToTheMenu() async throws {
        let container = try groupContainer([(Self.flagged, 8), (Self.plain, 0)], kinds: [.live])
        let rows = try await summaries(container, .live).map { LiveGroupRow(summary: $0) }
        try await assertMenu(
            flagged: rows.first { $0.groupTitle == Self.flagged }?.lockSubject,
            plain: rows.first { $0.groupTitle == Self.plain }?.lockSubject
        )
    }

    @Test func sourceChannelListRowsCarryTheProviderFlagToTheMenuForEveryKind() async throws {
        let container = try groupContainer([(Self.flagged, 8), (Self.plain, 0)], kinds: ChannelKind.allCases)
        for kind in ChannelKind.allCases {
            let rows = try await summaries(container, kind).map { GroupRow(summary: $0) }
            try await assertMenu(
                flagged: rows.first { $0.groupTitle == Self.flagged }?.lockSubject(sourceID: source, kind: kind),
                plain: rows.first { $0.groupTitle == Self.plain }?.lockSubject(sourceID: source, kind: kind)
            )
        }
    }

    @Test func sourceSwitchPreparationCarriesTheProviderFlagForFilmsSeriesAndLive() async throws {
        let container = try groupContainer([(Self.flagged, 8), (Self.plain, 0)], kinds: ChannelKind.allCases)
        let prepared = try await SourceSwitchPreparation.categories(
            sourceID: source, container: container, epoch: ContentLockEpoch(scope: openScope(), catalog: 0),
            star: .base(TitleGroupingReleaseGate.snapshot)
        )
        try await assertMenu(
            flagged: prepared.films.groups.first { $0.groupTitle == Self.flagged }?.lockSubject(kind: .vod),
            plain: prepared.films.groups.first { $0.groupTitle == Self.plain }?.lockSubject(kind: .vod)
        )
        try await assertMenu(
            flagged: prepared.series.groups.first { $0.groupTitle == Self.flagged }?.lockSubject(kind: .series),
            plain: prepared.series.groups.first { $0.groupTitle == Self.plain }?.lockSubject(kind: .series)
        )
        try await assertMenu(
            flagged: prepared.liveGroups.first { $0.groupTitle == Self.flagged }?.lockSubject,
            plain: prepared.liveGroups.first { $0.groupTitle == Self.plain }?.lockSubject
        )
    }

    @Test(arguments: 0..<3)
    func legacyDuplicateRowsReachTheMenuAsRecognized(shape: Int) async throws {
        // Altbestand: `nil` neben `""` (eine Anzeigezeile ohne Signal) und ein echtes Duplikat, dessen
        // Signal auf der von der Anzeige verworfenen Zeile steht.
        let shapes: [[(String?, Int)]] = [[(nil, 0), ("", 8)], [("", 0), (nil, 8)], [(nil, 0), (nil, 8)]]
        let container = try groupContainer(shapes[shape])
        let catalog = try await summaries(container, .vod).map { CatalogGroupRow(summary: $0) }
        #expect(!catalog.isEmpty)
        let model = await openModel()
        for row in catalog {
            let subject = row.lockSubject(kind: .vod)
            #expect(subject.isRecognized)
            #expect(model.groupLockEntry(subject) == .open)
        }
        let first = try #require(catalog.first?.lockSubject(kind: .vod))
        #expect(await model.performGroupLock(.open, first))
        #expect(model.lockList.exemptGroups == [groupKey(nil)])
        #expect(model.lockList.lockedGroups.isEmpty)
    }

    @Test func aLockedSessionNeitherListsTheRecognizedCategoryNorChangesAnythingFromAStaleMenu() async throws {
        let container = try groupContainer([(Self.flagged, 8), (Self.plain, 0)])
        let openRows = try await summaries(container, .vod).map { CatalogGroupRow(summary: $0) }
        let stale = try #require(openRows.first { $0.groupTitle == Self.flagged }?.lockSubject(kind: .vod))
        // Unter greifender Sperre taucht die Kategorie samt Zähler nicht in den Anzeigedaten auf.
        let enforced = ContentLockScope(snapshot: .enforced(ContentLockList()!))
        let hidden = try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: .vod, locks: enforced)
        #expect(hidden.summaries.map(\.groupTitle) == [Self.plain])
        #expect(hidden.summaries.allSatisfy { !$0.isRecognized })
        // Ein noch offenes Menü ändert nach dem Wieder-Sperren nichts.
        let model = await openModel()
        model.appEnteredBackground()
        #expect(model.groupLockEntry(stale) == nil)
        #expect(await model.performGroupLock(.open, stale) == false)
        #expect(model.lockList.exemptGroups.isEmpty)
        #expect(model.lockWriteFailure == .notSaved)
    }

    @Test func groupMenuOffersNothingOutsideAnOpenSession() async {
        let xxx = GroupLockSubject(key: groupKey("XXX Movies"), isRecognized: true)
        let open = await openModel()
        #expect(open.groupLockEntry(xxx) == .open)
        open.appEnteredBackground()
        #expect(open.groupLockEntry(xxx) == nil)
        let noPIN = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: true
        )
        await noPIN.load()
        #expect(noPIN.groupLockEntry(xxx) == nil)
    }

    @Test func groupMenuClosingAndOpeningAPlainCategoryTogglesTheExplicitLock() async {
        let kino = GroupLockSubject(key: groupKey("Kino"), isRecognized: false)
        let model = await openModel()
        #expect(model.groupLockEntry(kino) == .close)
        #expect(await model.performGroupLock(.close, kino))
        #expect(model.lockList.lockedGroups == [kino.key])
        #expect(model.groupLockEntry(kino) == .open)
        #expect(await model.performGroupLock(.open, kino))
        #expect(model.lockList.lockedGroups.isEmpty)
        #expect(model.lockList.exemptGroups.isEmpty)
    }
}
