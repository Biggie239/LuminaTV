#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// Messung der Haltezeit je Stapel der M3U-Klassen (B-908 P7-3a-2, Ziel Plan §31: Median höchstens 50 ms, Maximum höchstens
/// 150 ms): 20.000 Verzeichniszeilen, 2.000 offene Kandidaten, Stapel zu 200. **Tor** = Beginn des Stapels im Nutzerdatentor
/// bis nach dem Speichern (die Katalogklammer liegt darin). Die Belege werden vor den Toren gelesen und zählen nicht zur
/// Haltezeit. Ausgeschaltet, nur von Hand (`.disabled` lokal entfernen).
extension WatchProgressTitleStamp.NachstempelnM3UStand {
    private final class Marks: @unchecked Sendable {
        private let lock = NSLock()
        private var started: ContinuousClock.Instant?
        private(set) var gate: [Double] = []
        func start() { lock.withLock { started = .now } }
        func done() { lock.withLock { if let started { gate.append(Self.ms(.now - started)) } } }
        static func ms(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
    }

    @Test(.disabled("Messung, nur von Hand"), arguments: [false, true])
    func haltezeitJeStapel(favorite: Bool) async throws {
        let world = try TitleWorld()
        let context = ModelContext(world.container)
        for index in 0..<20_000 {
            context.insert(CachedSeries(
                sourceID: world.source, groupTitle: "Gruppe \(index % 20)", seriesKey: "serie \(index)", displayTitle: "S",
                generation: world.generation, titleKey: "t:\(index % 500)"
            ))
        }
        for index in 0..<2_000 {
            let group = "Gruppe \(index % 20)"
            if favorite {
                context.insert(FavoriteChannel(
                    channelStreamID: "", sourceID: world.source, kind: .series, seriesKey: "serie \(index)", seriesGroupTitle: group
                ))
            } else {
                context.insert(CachedChannel(
                    streamID: "e\(index)", name: "F", groupTitle: group, kind: .series, sourceID: world.source,
                    seriesKey: "serie \(index)", seasonNumber: 1, episodeNumber: 1, generation: world.generation, titleKey: ""
                ))
                context.insert(WatchProgress(
                    streamID: "e\(index)", sourceID: world.source, kind: .series, positionSeconds: 1, durationSeconds: 60
                ))
            }
        }
        try context.save()
        let marks = Marks()
        let clock = ContinuousClock.now
        let report = try await stamp(world) { probe, _ in
            probe.batchStarted = { marks.start() }
            probe.afterSave = { _ in marks.done() }
        }
        let sorted = marks.gate.sorted()
        print("MESSUNG \(favorite ? "Serien-Favoriten" : "M3U-Folgen"): gestempelt \(report.progressStamped + report.favoritesStamped), " +
              "Lauf \(Marks.ms(ContinuousClock.now - clock)) ms; Tor je Stapel: Median \(sorted[sorted.count / 2]) ms, Maximum \(sorted.last ?? 0) ms")
    }
}
#endif
