import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Kennungsumschreibung entwertet die Liste** (B-905 Stufe 2, Plan §21.3 W5, §21.12).
///
/// Ausgangslage jedes Tests: eine Playlist mit einem alten Live-Sender „ABC" (Rohkennung, wie ihn
/// Alt-Caches tragen) und einer sichtbaren Generation mit der Sendung „ABC" und gültiger Liste. Die
/// Umschreibung läuft über den echten Aufrufer, das Kanal-Ersetzen.
@Suite struct EPGChannelListRewriteTests {
    typealias Show = ReadOrderShow

    struct Setup {
        let store: FileBackedStore
        let cache: ChannelCacheRepository
        let source: UUID
        let generation: UUID
        var container: ModelContainer { store.container }
    }

    /// `duplicateMeta`: zusätzlich eine ältere Duplikat-Zeile mit demselben Marker und derselben Marke.
    static func setUp(duplicateMeta: Bool = true, rawID: String = "ABC") throws -> Setup {
        let store = try FileBackedStore()
        let source = UUID()
        try seedSource(sourceID: source, in: store.container)
        let context = ModelContext(store.container)
        context.insert(CachedChannel(streamID: "s0", name: "Sender", tvgID: rawID, kind: .live, sourceID: source))
        try context.save()
        let generation = try ChannelListStoreEdits.swapWithList(source, [Show(rawID, "Roh", from: -10, to: 50)], in: store.container)
        if duplicateMeta {
            let older = CachedSourceMeta(
                sourceID: source, lastRefreshedAt: CachedSourceMeta.neverRefreshed, activeProgrammeGeneration: generation
            )
            older.programmeChannelListGeneration = generation
            context.insert(older)
            try context.save()
        }
        #expect(try ChannelListStoreEdits.hasValidList(source, in: store.container))
        return Setup(store: store, cache: ChannelCacheRepository.make(modelContainer: store.container), source: source, generation: generation)
    }

    enum Caller: CaseIterable {
        case unscoped, liveKind
    }

    static func replaceLiveChannels(_ setup: Setup, via caller: Caller = .liveKind, tvgID: String = "ABC") async throws {
        let channels = [CachedChannelDTO(streamID: "s0", name: "Sender", tvgID: tvgID, kind: .live)]
        switch caller {
        case .unscoped: try await setup.cache.replaceChannels(sourceID: setup.source, channels)
        case .liveKind: try await setup.cache.replaceChannels(sourceID: setup.source, kind: .live, channels)
        }
    }

    static func programmeIDs(_ setup: Setup) throws -> [String] {
        let source = setup.source
        return try ModelContext(setup.container).fetch(FetchDescriptor<CachedProgramme>(
            predicate: #Predicate { $0.sourceID == source }
        )).map(\.channelTvgID)
    }

    static func marks(_ setup: Setup) throws -> [UUID?] {
        let source = setup.source
        return try ModelContext(setup.container).fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == source }
        )).map(\.programmeChannelListGeneration)
    }

    /// Die verbotene Lage: eine umgeschriebene Zeile neben einer noch gültigen alten Liste.
    static func renamedRowNextToValidList(_ setup: Setup) throws -> Bool {
        try programmeIDs(setup).contains("abc") && ChannelListStoreEdits.hasValidList(setup.source, in: setup.container)
    }

    // MARK: - Erfolg

    /// Beide Aufrufer: Der erste umgeschriebene Stapel leert die Marke auf **allen** Meta-Zeilen der
    /// Quelle; der Marker bleibt.
    @Test(arguments: Caller.allCases)
    func theFirstRewrittenBatchClearsTheMarkOnEveryMetaRow(caller: Caller) async throws {
        let setup = try Self.setUp()
        try await Self.replaceLiveChannels(setup, via: caller)

        #expect(try Self.programmeIDs(setup) == ["abc"])
        #expect(try Self.marks(setup).allSatisfy { $0 == nil })
        #expect(try ProgrammeFetch.activeGeneration(sourceID: setup.source, in: ModelContext(setup.container)) == setup.generation)
        #expect(try !ChannelListStoreEdits.hasValidList(setup.source, in: setup.container))
    }

    /// Nichts umzuschreiben: Die Marke bleibt — entwertet wird erst am tatsächlich geänderten Stapel.
    @Test func withoutARawIDTheMarkStays() async throws {
        let setup = try Self.setUp(rawID: "abc")
        try await Self.replaceLiveChannels(setup, tvgID: "abc")
        #expect(try Self.programmeIDs(setup) == ["abc"])
        #expect(try ChannelListStoreEdits.hasValidList(setup.source, in: setup.container))
    }

    /// Die echte Umschreibung erzeugt den Zustand, den C27 im Lesetest W5-gleich herstellt — und der
    /// Leser findet den Treffer im schon benutzten Kontext danach (zweiter Versuch über die Vorprobe).
    @Test func afterTheRealRewriteTheReaderFindsTheRenamedRow() async throws {
        let setup = try Self.setUp(duplicateMeta: false)
        let device = try EPGDevice(container: setup.container)
        let playlist = UUID()
        try device.addPlaylist(playlist)
        try ReadOrderStoreEdits.swapRaw(playlist, [Show("zz", "Füll", from: -10, to: 50)], in: setup.container)
        let context = ModelContext(setup.container)
        let source = setup.source
        let row = try #require(try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == source })).first)
        row.epgOverrideSetAt = EPGReadOrderFixture.t0
        try context.save()
        try ProgrammeReadChannelListTests.setCustomOrigin(of: setup.source, in: setup.container)
        let store = ProgrammeStore.make(modelContainer: setup.container)
        await store.setReadScopeGateForTesting(true)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "abc", name: "", shiftSeconds: 0))
        let before = try await store.nowNextBatch(lookups: [lookup], sourceID: playlist, at: EPGReadOrderFixture.t0)
        #expect(before.results[lookup]?.now == nil, "die Liste kennt nur die rohe Form")

        try await Self.replaceLiveChannels(setup)

        let after = try await store.nowNextBatch(lookups: [lookup], sourceID: playlist, at: EPGReadOrderFixture.t0)
        #expect(after.results[lookup]?.now?.title == "Roh")
    }

    // MARK: - Fehlerwege (§21.12)

    enum Failure: CaseIterable {
        /// Das Laden der Meta-Zeilen scheitert — vor jeder Änderung.
        case metaLoad
        /// Das erste Speichern scheitert am Reset-Riegel (der echte Speicherweg).
        case firstSaveReset
        /// Ein Fehler zwischen erster Änderung und Speichern (der eigene Rücksetzpfad).
        case firstSaveThrowing
    }

    struct InjectedFailure: Error {}

    /// Nach dem Fehler speichert ein anderer Vorgang im selben Kontext; ein zweiter Kontext sieht danach
    /// weder eine umgeschriebene Zeile neben gültiger alter Liste noch eine halb geleerte Marke. Ein
    /// Lauf ohne Fehler schreibt danach wie gewohnt um.
    @Test(arguments: Failure.allCases)
    func aFailedRewriteLeavesNeitherRenamedRowsNorClearedMarksBehind(failure: Failure) async throws {
        let setup = try Self.setUp()
        let gate = ActivityQuiesce()
        let hook: @Sendable (ChannelCacheRepository.LegacyIDRewriteStep) throws -> Void = { step in
            switch (failure, step) {
            case (.metaLoad, .loadingMeta), (.firstSaveThrowing, .saving): throw InjectedFailure()
            case (.firstSaveReset, .saving): gate.engage()
            default: break
            }
        }

        try await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: (any Error).self) {
                try await ChannelCacheRepository.$legacyIDRewriteHookForTest.withValue(hook) {
                    try await Self.replaceLiveChannels(setup)
                }
            }
            gate.release()
            #expect(await !setup.cache.hasUnsavedChangesForTest(), "nichts liegt halb im Kontext")
            try await setup.cache.markRefreshed(sourceID: setup.source)
        }

        #expect(try !Self.renamedRowNextToValidList(setup))
        #expect(try Self.programmeIDs(setup) == ["ABC"], "nichts umgeschrieben")
        #expect(try Self.marks(setup).allSatisfy { $0 == setup.generation }, "keine Marke halb geleert")

        try await Self.replaceLiveChannels(setup)
        #expect(try Self.programmeIDs(setup) == ["abc"])
        #expect(try Self.marks(setup).allSatisfy { $0 == nil })
    }
}
