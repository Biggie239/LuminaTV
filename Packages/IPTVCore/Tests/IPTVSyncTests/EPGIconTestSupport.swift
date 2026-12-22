import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Gemeinsame Hilfen der Logo-Tests (B-904).
/// Ein Sender der erzeugten Test-Feeds.
struct EPGIconChannel {
    let id: String
    let names: [String]
    let icon: String?
}

struct EPGIconFixture {
    let container: ModelContainer
    let cache: ChannelCacheRepository
    let sourceID: UUID

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        cache = ChannelCacheRepository.make(modelContainer: container)
        sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
    }

    /// Ein Feed aus Senderdefinitionen (Kennung, Namen, Icon) und optionalen Sendungen.
    static func feed(
        channels: [EPGIconChannel],
        programmesOn: [String] = []
    ) -> String {
        let sender = channels.map { channel in
            let namen = channel.names.map { "<display-name>\($0)</display-name>" }.joined()
            let icon = channel.icon.map { "<icon src=\"\($0)\"/>" } ?? ""
            return "<channel id=\"\(channel.id)\">\(namen)\(icon)</channel>"
        }.joined()
        let sendungen = programmesOn.map {
            "<programme channel=\"\($0)\" start=\"20990701120000 +0000\" stop=\"20990701130000 +0000\"><title>T</title></programme>"
        }.joined()
        return "<tv>\(sender)\(sendungen)</tv>"
    }

    func writeFeed(_ xml: String) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "epg-icons-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        return url
    }

    @discardableResult
    func importFeeds(_ xmls: [String], batchSize: Int = 2000) async throws -> Int {
        let urls = try xmls.map(writeFeed)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        return try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: urls, batchSize: batchSize)
    }

    /// Alle Icon-Zeilen der Quelle, auch die unsichtbaren — über einen frischen Kontext.
    func allIconRows(of source: UUID? = nil) throws -> [CachedEPGChannelIcon] {
        let id = source ?? sourceID
        return try ModelContext(container).fetch(
            FetchDescriptor<CachedEPGChannelIcon>(predicate: #Predicate { $0.sourceID == id })
        )
    }

    func activeGeneration() throws -> UUID? {
        try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: ModelContext(container))
    }

    /// Das sichtbare Logo je Kennung, gelesen über den echten Lesepfad.
    func visibleIcon(forID id: String) async throws -> String? {
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "", shiftSeconds: nil))
        let key = lookup.iconKey(sourceID: sourceID)
        let read = try await ProgrammeStore(modelContainer: container).channelIcons(keys: [key])
        return read.addresses[key]
    }
}

enum EPGIconTestError: Error { case missing, injected }

extension ChannelCacheRepository {
    /// Test-Naht auf der gemeinsamen Umschwenk-Wirbelsäule: ein frei wählbarer Schreibblock unter
    /// einer Staging-Generation, ausgeführt im Aktor. Nötig, um Fehler NACH dem Schreiben der Icons
    /// zu erzeugen — den Fall, den kein Feed von außen herbeiführen kann.
    ///
    /// Freier Schreibblock, also nie eine Listenfreigabe (B-905 Stufe 2): Eine Liste, die
    /// der Block anlegt, ist nicht vom Sammler gedeckt; Phase ③ leert die Marke immer.
    func swapForTest(
        sourceID: UUID, write: @Sendable (ModelContext, UUID) throws -> Void
    ) throws {
        try withProgrammeGenerationSwap(sourceID: sourceID, channelList: .never) { generation in
            try write(modelContext, generation)
        }
    }

    /// Test-Naht auf den Nachlauf des Umschwenks (Löschweg 3), losgelöst vom Vorlauf.
    func reclaimForTest(sourceID: UUID, activeGeneration: UUID) {
        reclaimSpaceAfterSwap(sourceID: sourceID, activeGeneration: activeGeneration)
    }

    /// Test-Naht auf `deleteExistingProgrammes` (Löschweg 5), das sonst keinen Aufrufer hat.
    func clearExistingProgrammesForTest(sourceID: UUID) throws {
        try deleteExistingProgrammes(sourceID: sourceID)
        try modelContext.save()
    }
}
