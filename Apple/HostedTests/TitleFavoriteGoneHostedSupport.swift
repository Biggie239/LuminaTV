import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Zählt und steuert den Leser der entfernten Anker der gehosteten Tests: Er ruft den echten Leser des Katalogs, zählt jeden
/// Aufruf und kann einen Lesefehler liefern. Alle Titel und Kennungen sind erfunden.
final class GoneReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failing = false

    struct ReadFailure: Error {}

    var calls: Int { lock.withLock { count } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }

    var reader: TitleFavoriteGoneReader {
        { [self] container, deck, locks, enabled in
            let shouldFail = lock.withLock { () -> Bool in
                count += 1
                return failing
            }
            if shouldFail { throw ReadFailure() }
            return try await DetailVersionReading.liveGone(container, deck, locks, enabled)
        }
    }
}

@MainActor extension DetailVersionWorld {
    /// Ein kurzes Ruhefenster für eine **Negativaussage** („keine weiteren Läufe“): zehn Wechsel des Hauptakteurs mit je 10 ms. Eine
    /// Schleife wie die gemessene (rund 200 Lesungen je Sekunde) zeigte sich darin mehrfach. Positivaussagen warten nie so.
    func quiet() async {
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
    }

    // swiftlint:disable large_tuple
    /// Wie `favHost`, aber mit Favoritenzeilen auf **entfernten** Fassungen (`gone`: Anker ohne Katalogzeile, mit der Kennung
    /// des Titels) und dem zählenden Leser der entfernten Anker.
    func goneHost(
        ids: [String], gone: [String], reader: DetailVersionDeckReader, rows: [String] = [], model: ParentalControlModel? = nil
    ) throws -> (hosted: DetailVersionHosted, container: ModelContainer, log: GoneReadLog) {
        let box = TitleFavoriteContainerBox()
        let base = favSeed(box, ids: ids, rows: rows)
        let source = sourceSnapshot.id
        let seed: (ModelContainer) throws -> Void = { container in
            try base(container)
            let context = ModelContext(container)
            for id in gone { context.insert(Self.goneRow(id, source: source)) }
            try context.save()
        }
        let hosted = try host(reader: reader, model: model, seed: seed)
        hosted.probe.titleStarGate = { TitleGroupingReleaseGate.$testOverride.withValue(true) { TitleGroupingReleaseGate.snapshot.isOpen } }
        let log = GoneReadLog()
        hosted.probe.goneReader = log.reader
        return (hosted, box.container!, log)
    }
    // swiftlint:enable large_tuple

    static func goneRow(_ id: String, source: UUID, key: String = TitleFavoriteHosted.key) -> FavoriteChannel {
        let row = FavoriteChannel(channelStreamID: id, sourceID: source, kind: .vod)
        row.titleKey = key
        return row
    }
}

@MainActor extension StarScenarios {
    /// **GS10, GS11:** Eine einzige freie Fassung und ein Favorit auf einer entfernten (Anker ohne Katalogzeile, Kennung des
    /// Decks): Der Titel-Stern leuchtet; ein Tipp entfernt beide Zeilen; danach steht wieder der Basis-Stern ohne Lesung.
    /// `directory` wählt die Form des Ankers (M3U-Verzeichnis statt Stream-Kennung).
    func scenarioSingleVersionLightsViaGone(directory: Bool) async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(ids: ["a"]))
            let log = GoneReadLog()
            rig.recorder.goneReader = log.reader
            let context = ModelContext(rig.container)
            let row = directory
                ? FavoriteChannel(channelStreamID: "", sourceID: rig.sourceID, kind: .series, seriesKey: "x", seriesGroupTitle: "Gx")
                : FavoriteChannel(channelStreamID: "x", sourceID: rig.sourceID, kind: .series)
            row.titleKey = rig.deckKey
            context.insert(row)
            // Ohne gestempelte Ableitung gälte die Verzeichnis-Heilung als offen (F-9): dann ist die Menge `.none`.
            if directory { context.insert(CachedSeriesDerivation(sourceID: rig.sourceID, version: SeriesGrouping.derivationVersion)) }
            try context.save()
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            await quiet()
            #expect(rig.recorder.goneRuns == [.adopted] && log.calls == 1)
            starTap(rig)
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rig.anchors().isEmpty, "auch die Zeile der entfernten Fassung ist weg")
            await settle { rig.recorder.goneRuns.contains(.skipped) }
            #expect(rig.recorder.goneRuns.contains(.skipped))
            await rig.close()
        }
    }
}
#endif
