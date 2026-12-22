#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// Die Katalog-Revision je Quelle (`CatalogRevision`) zählt am Katalog-Tor (`SourceWriteGate.shared`) Beginn und Ende
/// jedes Schreibers, auch bei Fehler und Abbruch; ungerade heißt „Schreiber im Tor“.
@Suite struct CatalogRevisionTests {
    @Test func dasKatalogTorZaehltBeginnUndEndeAufJedemAusgang() async throws {
        let source = UUID()
        let start = CatalogRevision.shared.value(sourceID: source)
        try await SourceWriteGate.withExclusiveAccess(sourceID: source) {
            #expect(CatalogRevision.shared.value(sourceID: source) == start + 1, "im Tor: ungerade")
            #expect(!CatalogRevision.isQuiet(CatalogRevision.shared.value(sourceID: source)))
        }
        #expect(CatalogRevision.shared.value(sourceID: source) == start + 2)
        struct Boom: Error {}
        await #expect(throws: Boom.self) { try await SourceWriteGate.withExclusiveAccess(sourceID: source) { throw Boom() } }
        #expect(CatalogRevision.shared.value(sourceID: source) == start + 4, "auch der Fehler zählt das Ende")
        let task = Task { try await SourceWriteGate.withExclusiveAccess(sourceID: source) { try await Task.sleep(for: .seconds(5)) } }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        _ = try? await task.value
        #expect(CatalogRevision.shared.value(sourceID: source) == start + 6, "auch der Abbruch zählt das Ende")
        try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: .syncedUserData) {}
        #expect(CatalogRevision.shared.value(sourceID: source) == start + 6, "das Nutzerdaten-Tor zählt nicht")
    }

    @Test func eineEchteSerienHeilungErhoehtDieRevision() async throws {
        let world = try TitleWorld()
        try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 1, episode: 1)
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        #expect(try await repository.needsSeriesDirectoryHeal(sourceID: world.source), "veraltete Serienableitung")
        let before = CatalogRevision.shared.value(sourceID: world.source)
        try await repository.healSeriesDirectoryIfNeeded(sourceIDs: [world.source])
        let after = CatalogRevision.shared.value(sourceID: world.source)
        #expect(after > before && CatalogRevision.isQuiet(after), "Beginn und Ende der echten Heilung, ruhig danach")
    }
}
#endif
