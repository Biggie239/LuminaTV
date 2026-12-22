import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Die Listenmarke** (B-905 Stufe 2, Plan §21.3 W3, W6, W7; §21.10 B19, B22, B23, C28, C34).
///
/// Die Marke ist die einzige Stelle, an der eine Liste gültig wird. Diese Tests prüfen, dass sie nach
/// jedem öffentlichen Schreibweg genau dann gleich dem Marker ist, wenn genau eine Listenzeile der
/// Generation im Store steht und diese jede Sendungszeile deckt — und dass kein Fehler- oder Abbruchweg
/// eine Marke hinterlässt, die auf eine unvollständige oder unsichtbare Liste zeigt.
@Suite struct EPGChannelListMarkTests {
    typealias Fixture = EPGIconFixture
    typealias Write = EPGChannelListWriteTests

    static let base = Date(timeIntervalSince1970: 4_000_000_000)

    static func dtos(_ ids: [String]) -> [CachedProgrammeDTO] {
        ids.enumerated().map { index, id in
            CachedProgrammeDTO(
                channelTvgID: id, title: "T\(index)", start: base, stop: base.addingTimeInterval(Double(60 * (index + 1)))
            )
        }
    }

    static func order(_ source: UUID, _ purpose: EPGOrderPurpose = .import) -> EPGOrder {
        EPGOrder(
            storeID: source, attemptID: UUID(), purpose: purpose, addressVersionID: nil, sourcesGateIsOpen: true
        )
    }

    /// Marker und Marke der gewählten Zeile, über einen frischen Kontext.
    static func markerAndMark(_ fx: Fixture) throws -> (marker: UUID?, mark: UUID?) {
        let meta = try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: fx.sourceID, in: ModelContext(fx.container))
        return (meta?.activeProgrammeGeneration, meta?.programmeChannelListGeneration)
    }

    /// Die Eigenschaft nach einem gelungenen Schreibweg: Marke gleich Marker, genau eine Listenzeile
    /// dieser Generation, und sie deckt jede Zeile.
    static func expectValidCoveringList(_ fx: Fixture, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (marker, mark) = try markerAndMark(fx)
        #expect(marker != nil && mark == marker, "Marke gleich Marker", sourceLocation: sourceLocation)
        try Write.expectListCoversEveryRow(fx, sourceLocation: sourceLocation)
    }

    // MARK: - Obermenge mit Marke über jeden öffentlichen Schreibweg (W1, W3, C28)

    enum WritePath: CaseIterable {
        case streamingOneFeed, streamingSeveralFeeds, externalTruncated, array, emptyPath
        case orderedArray, orderedStreaming, clearRule
    }

    static func run(_ path: WritePath, on fx: Fixture) async throws {
        let feed = Write.feed([
            Write.programme("a.de", from: "100000", to: "110000"),
            Write.programme("b.de", from: "100000", to: "120000"),
            Write.programme("a.de", from: "120000", to: "140000")
        ], channels: ["a.de", "b.de"])
        let allow = RecordingOrderGuard()
        switch path {
        case .streamingOneFeed:
            try await fx.importFeeds([feed])
        case .streamingSeveralFeeds:
            try await fx.importFeeds([feed, Write.feed([Write.programme("c.de", from: "090000", to: "230000")])], batchSize: 2)
        case .externalTruncated:
            let url = try fx.writeFeed(feed)
            defer { try? FileManager.default.removeItem(at: url) }
            var limits = EPGExternalLimits()
            limits.programmeCount = 2
            limits.previewSpan = 1e11
            let options = ChannelCacheRepository.StreamingWriteOptions(
                dedupChannelIDLimit: 100, epgOrigin: .unchanged, retainingFrom: nil,
                external: ChannelCacheRepository.ExternalStreamingOptions(rules: EPGExternalStreamRules(limits: limits, now: Date()))
            )
            _ = try await fx.cache.replaceProgrammesStreaming(
                sourceID: fx.sourceID, streamingFromFeeds: [url], batchSize: 2000, onBatch: nil, options: options
            )
        case .array:
            try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, dtos(["x.de", "X.de", "y.de"]))
        case .emptyPath:
            try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, [])
        case .orderedArray:
            try await fx.cache.replaceProgrammes(order: order(fx.sourceID), dtos(["o.de"]), epgOrigin: .unchanged, orderGuard: allow)
        case .orderedStreaming:
            let url = try fx.writeFeed(feed)
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await fx.cache.replaceProgrammes(order: order(fx.sourceID), streamingFromFeeds: [url], orderGuard: allow)
        case .clearRule:
            try await fx.cache.clearProgrammes(order: order(fx.sourceID, .clear(.r1)), epgOrigin: .unchanged, orderGuard: allow)
        }
    }

    @Test(arguments: WritePath.allCases)
    func everyPublicWritePathLeavesAValidMarkWhoseListCoversEveryRow(path: WritePath) async throws {
        let fx = try Fixture()
        // Ein Vorbestand, damit auch der Wechsel von einer gültigen Marke zur nächsten geprüft ist.
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, Self.dtos(["vorher.de"]))
        let before = try #require(try Self.markerAndMark(fx).mark)

        try await Self.run(path, on: fx)

        try Self.expectValidCoveringList(fx)
        #expect(try Self.markerAndMark(fx).mark != before, "\(path): die Marke gehört zur neuen Generation")
        #expect(try ChannelListStoreEdits.lists(of: fx.sourceID, in: fx.container).count == 1, "der Nachlauf räumt die alte Liste")
    }

    // MARK: - W7 / C28: Überlauf heißt keine Marke

    @Test(arguments: [false, true])
    func anOverflowClearsAPreviouslyValidMark(streaming: Bool) async throws {
        let fx = try Fixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, Self.dtos(["a.de"]))
        #expect(try Self.markerAndMark(fx).mark != nil)

        try await ChannelCacheRepository.$channelListLimitForTest.withValue(1) {
            if streaming {
                try await fx.importFeeds([Write.feed(["a.de", "b.de"].map { Write.programme($0, from: "100000", to: "110000") })])
            } else {
                try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, Self.dtos(["a.de", "b.de"]))
            }
        }
        let (marker, mark) = try Self.markerAndMark(fx)
        #expect(marker != nil && mark == nil, "Überlauf: neuer Marker, keine Marke")
        #expect(try ChannelListStoreEdits.lists(of: fx.sourceID, in: fx.container).isEmpty)
    }

    // MARK: - B19: überholter Auftrag

    @Test(arguments: [false, true])
    func b19ASupersededOrderLeavesNoMarkAndNoVisibleList(streaming: Bool) async throws {
        let fx = try Fixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, Self.dtos(["alt.de"]))
        let (oldMarker, oldMark) = try Self.markerAndMark(fx)
        let denying = RecordingOrderGuard()
        denying.deny(.marker)

        await #expect(throws: EPGOrderSuperseded.self) {
            if streaming {
                let url = try fx.writeFeed(Write.feed([Write.programme("neu.de", from: "100000", to: "110000")]))
                defer { try? FileManager.default.removeItem(at: url) }
                _ = try await fx.cache.replaceProgrammes(
                    order: Self.order(fx.sourceID), streamingFromFeeds: [url], orderGuard: denying
                )
            } else {
                try await fx.cache.replaceProgrammes(
                    order: Self.order(fx.sourceID), Self.dtos(["neu.de"]), epgOrigin: .unchanged, orderGuard: denying
                )
            }
        }

        let (marker, mark) = try Self.markerAndMark(fx)
        #expect(marker == oldMarker && mark == oldMark, "Marker und Marke bleiben beim alten Stand")
        #expect(try ChannelListStoreEdits.lists(of: fx.sourceID, in: fx.container).map(\.generation) == [oldMarker].compactMap { $0 })
        #expect(denying.recorded == [.marker], "geprüft wurde vor dem Marker, also nach der gespeicherten Staging-Liste")
        try Self.expectValidCoveringList(fx)
    }

    // MARK: - B22 und B23: Speicherfehler am Marker, Reset vor der Markerfreigabe

    /// B22: Das Speichern von Marker und Marke scheitert (Reset-Riegel greift genau am Marker). Danach
    /// speichert ein fremder Vorgang im SELBEN Kontext — die Marke darf dabei nicht nachträglich auf die
    /// verworfene Generation wandern.
    @Test func b22AFailedMarkerSaveLeavesTheMarkUnchangedEvenAfterAnotherSave() async throws {
        let fx = try Fixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, Self.dtos(["alt.de"]))
        let (oldMarker, oldMark) = try Self.markerAndMark(fx)
        let gate = ActivityQuiesce()
        let engaging = RecordingOrderGuard()
        engaging.onCall { if $0 == .marker { gate.engage() } }

        try await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await fx.cache.replaceProgrammes(
                    order: Self.order(fx.sourceID), Self.dtos(["neu.de"]), epgOrigin: .unchanged, orderGuard: engaging
                )
            }
            gate.release()
            #expect(await !fx.cache.hasUnsavedChangesForTest(), "nichts bleibt im Kontext liegen")
            // Der fremde Speichervorgang: Zeitstempel derselben Quelle, im selben Kontext.
            try await fx.cache.markRefreshed(sourceID: fx.sourceID)
        }

        let (marker, mark) = try Self.markerAndMark(fx)
        #expect(marker == oldMarker && mark == oldMark)
        try Self.expectValidCoveringList(fx)
    }

    /// B23: Ein Reset beginnt zwischen der gespeicherten Staging-Liste (②) und der Markerfreigabe (③).
    /// Die Staging-Liste liegt schon im Store — die Marke darf trotzdem nie auf sie zeigen, auch nicht
    /// nach dem Reset und einem späteren Speichervorgang. Der nächste Import räumt sie und setzt eine
    /// neue, gültige Marke.
    @Test func b23AResetBetweenTheStoredStagingListAndTheMarkerNeverShowsTheMark() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Write.feed([Write.programme("alt.de", from: "100000", to: "110000")])])
        let (oldMarker, oldMark) = try Self.markerAndMark(fx)
        let gate = ActivityQuiesce()
        let engaging = RecordingOrderGuard()
        let stagedLists = ListCounter()
        engaging.onCall { [container = fx.container, source = fx.sourceID] call in
            guard call == .marker else { return }
            // In diesem Augenblick steht die Staging-Liste schon im Store (② ist gespeichert).
            stagedLists.value = (try? ChannelListStoreEdits.lists(of: source, in: container).count) ?? -1
            gate.engage(.resetInProgress)
        }
        let url = try fx.writeFeed(Write.feed([Write.programme("neu.de", from: "100000", to: "110000")]))
        defer { try? FileManager.default.removeItem(at: url) }

        try await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await fx.cache.replaceProgrammes(
                    order: Self.order(fx.sourceID), streamingFromFeeds: [url], orderGuard: engaging
                )
            }
            gate.release()
            try await fx.cache.markRefreshed(sourceID: fx.sourceID)
        }

        #expect(stagedLists.value == 2, "Vorbestand und Staging-Liste standen beide im Store")
        let (marker, mark) = try Self.markerAndMark(fx)
        #expect(marker == oldMarker && mark == oldMark, "die Marke erscheint nicht auf der Staging-Generation")
        let foreign = try ChannelListStoreEdits.lists(of: fx.sourceID, in: fx.container).filter { $0.generation != oldMarker }
        #expect(foreign.allSatisfy { $0.generation != mark }, "eine liegengebliebene Staging-Liste bleibt unsichtbar")

        try await fx.importFeeds([Write.feed([Write.programme("danach.de", from: "100000", to: "110000")])])
        try Self.expectValidCoveringList(fx)
        #expect(try ChannelListStoreEdits.lists(of: fx.sourceID, in: fx.container).count == 1)
    }

    // MARK: - Sichtbarkeit auf einem echten Store

    /// Die Marke ist aus einem **zweiten** Kontext auf einem dateigestützten Store sichtbar — und aus
    /// einem Kontext, der vor dem Import schon gelesen hat.
    @Test func theMarkIsVisibleFromASecondAndFromAnAlreadyUsedContextOnAFileBackedStore() async throws {
        let file = try FileBackedStore()
        let source = UUID()
        try seedSource(sourceID: source, in: file.container)
        let cache = ChannelCacheRepository.make(modelContainer: file.container)
        let early = ModelContext(file.container)
        #expect(try early.fetch(FetchDescriptor<CachedSourceMeta>()).isEmpty)

        try await cache.replaceProgrammes(sourceID: source, Self.dtos(["a.de"]))
        let first = try #require(try ChannelListStoreEdits.mark(of: source, in: file.container))
        let earlyMeta = try #require(try early.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(earlyMeta.programmeChannelListGeneration == first && earlyMeta.activeProgrammeGeneration == first)

        try await cache.replaceProgrammes(sourceID: source, Self.dtos(["b.de"]))
        let second = try #require(try ChannelListStoreEdits.mark(of: source, in: file.container))
        #expect(second != first)
        let again = try #require(try early.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(again.programmeChannelListGeneration == second, "der schon benutzte Kontext sieht die neue Marke")
    }

    // MARK: - W6 / C34: Zusammenführung doppelter Meta-Zeilen

    @Test func adoptCarriesTheMarkAsAUnitWithTheMarker() {
        let marker = UUID()
        let source = CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: .now, activeProgrammeGeneration: marker)
        source.programmeChannelListGeneration = marker
        let target = CachedSourceMeta(sourceID: source.sourceID, lastRefreshedAt: .now)
        target.programmeChannelListGeneration = UUID()
        target.adopt(.programme, from: source)
        #expect(target.activeProgrammeGeneration == marker && target.programmeChannelListGeneration == marker)

        let catalogOnly = CachedSourceMeta(sourceID: source.sourceID, lastRefreshedAt: .now)
        catalogOnly.adopt(.catalog(.live), from: source)
        #expect(catalogOnly.programmeChannelListGeneration == nil, "eine Katalogart nimmt die Marke nicht mit")
    }

    /// Duplikat-Fälle (B-939) mit Marke: Der Leser nimmt Marker UND Marke aus derselben gewählten Zeile;
    /// die Zusammenführung ändert daran nichts — eine Marke wandert nur mit ihrem Marker.
    enum DuplicateCase: CaseIterable {
        /// Ältere Zeile mit Marker und Marke, jüngere ohne Marker: Liste gültig, auch nach dem Zusammenführen.
        case markOnTheOlderMarkerRow
        /// Jüngere Zeile mit Marker ohne Marke, ältere mit demselben Marker und Marke: ungültig (Marke
        /// einer anderen Zeile zählt nicht), auch nach dem Zusammenführen.
        case markOnlyOnTheUnchosenRow
        /// Jüngere Zeile ohne Marker trägt eine fremde Marke, ältere Marker ohne Marke: ungültig.
        case foreignMarkOnTheSurvivor
    }

    @Test(arguments: DuplicateCase.allCases)
    func duplicateMetaRowsNeverPairAMarkWithAForeignMarker(duplicate: DuplicateCase) async throws {
        let fx = try EPGReadOrderFixture()
        // Eine Playlist mit Marker-Altfeld (Regel 3): Ihr Zeitstempel-Schreiber führt die Zeilen zusammen.
        let external = try fx.addPlaylist(legacyField: true)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [ReadOrderShow("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let generation = try ChannelListStoreEdits.swapWithList(
            external, [ReadOrderShow("e", "Extern", from: -10, to: 50)], in: fx.container
        )
        try ProgrammeReadChannelListTests.setCustomOrigin(of: external, in: fx.container)
        let context = ModelContext(fx.container)
        let original = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == external }
        )).first)
        original.lastRefreshedAt = EPGReadOrderFixture.at(-100)
        let younger = CachedSourceMeta(sourceID: external, lastRefreshedAt: EPGReadOrderFixture.at(0))
        younger.epgOriginRaw = M3UEPGAddressResolution.Origin.custom.storageRaw
        let expectedValid: Bool
        switch duplicate {
        case .markOnTheOlderMarkerRow:
            expectedValid = true
        case .markOnlyOnTheUnchosenRow:
            younger.activeProgrammeGeneration = generation
            expectedValid = false
        case .foreignMarkOnTheSurvivor:
            younger.programmeChannelListGeneration = UUID()
            original.programmeChannelListGeneration = nil
            expectedValid = false
        }
        context.insert(younger)
        try context.save()
        let store = await fx.store(gateOpen: true)
        let strict = EPGReadStore(storeID: external, access: .strict(generation: generation))
        #expect(try await store.nowNextRead(lookup: fx.lookup("e"), sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
            .version?.stores.contains(strict) == true, "der Bestand steht in der Lesereihenfolge")

        #expect(try await store.listedStoresForTesting(playlist: fx.playlist).contains(strict) == expectedValid, "vorher")
        try await fx.cache.markRefreshed(sourceID: external)
        #expect(try ModelContext(fx.container).fetchCount(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == external }
        )) == 1, "zusammengeführt")
        #expect(try await store.listedStoresForTesting(playlist: fx.playlist).contains(strict) == expectedValid, "nachher")
        #expect(try ChannelListStoreEdits.hasValidList(external, in: fx.container) == expectedValid)
        #expect(try await fx.pageTitle(store, "e") == "Extern", "das Ergebnis hängt an der Liste nie")
    }
}

/// Ein Zähler, den ein `@Sendable`-Haken setzen darf.
final class ListCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
