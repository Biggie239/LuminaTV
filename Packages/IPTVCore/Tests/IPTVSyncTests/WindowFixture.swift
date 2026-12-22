import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Gemeinsame Hilfen der Rasterabfrage-Tests (B-878 B2).
struct WindowFixture {
    /// 2023-11-14 22:13:20 UTC.
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let container: ModelContainer
    let sourceID: UUID
    let store: ProgrammeStore

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        store = ProgrammeStore(modelContainer: container)
    }

    struct Row {
        let id: String
        let title: String
        let from: Double
        let to: Double
        var desc: String?
        var sourceID: UUID?
    }

    func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

    func lookup(
        _ id: String?, name: String = "Sender", shiftSeconds: Int? = nil
    ) -> LiveProgrammeLayout.ChannelLookup {
        LiveProgrammeLayout.channelLookup(tvgID: id, name: name, shiftSeconds: shiftSeconds)!
    }

    func insert(_ row: Row) async throws {
        try await store.insertForTest(CachedProgramme(
            channelTvgID: row.id, title: row.title, desc: row.desc,
            start: at(row.from), stop: at(row.to), sourceID: row.sourceID
        ))
    }

    func titles(_ rows: [GridProgramme]?) -> [String] { rows?.map(\.title) ?? [] }
}
