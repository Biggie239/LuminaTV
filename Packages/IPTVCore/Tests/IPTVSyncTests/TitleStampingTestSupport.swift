#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// Die gemeinsame Bühne der Nachstempel-Tests (B-908 P7-3a-1): ein Lauf mit ausdrücklich gebundenen Toren (Schreib-Tor,
/// Nachstempel-Tor, Nutzerschalter in privaten Defaults, eigene Reset-Sperre). Kein Test hängt am Build-Wert.
protocol NachstempelBed {}

extension NachstempelBed {
    typealias Probe = TitleStamping.Probe

    /// Ein Lauf. `configure` bekommt die Prüfnähte und die privaten Defaults des Laufs (für den Nutzerschalter).
    func stamp(
        _ world: TitleWorld,
        write: Bool = true, stampGate: Bool = true, switchOn: Bool = true, quiesce: ActivityQuiesce = ActivityQuiesce(),
        using existing: TitleStamping? = nil,
        configure: (inout Probe, TitleStamping.UncheckedDefaults) -> Void = { _, _ in }
    ) async throws -> TitleStamping.Report {
        let suite = "nachstempeln-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        TitleGroupingUserSetting.setEnabled(switchOn, in: defaults)
        var probe = Probe()
        probe.defaults = .init(value: defaults)
        configure(&probe, probe.defaults!)
        let actor = existing ?? TitleStamping(modelContainer: world.container)
        return try await ActivityQuiesce.$current.withValue(quiesce) {
            try await TitleGroupingReleaseGate.$testOverride.withValue(write) {
                try await TitleStampingReleaseGate.$testOverride.withValue(stampGate) {
                    try await Probe.$current.withValue(probe) { try await actor.stamp(sourceID: world.source) }
                }
            }
        }
    }

    func key(_ world: TitleWorld, progress id: String) throws -> String? {
        try world.progressRows().first { $0.streamID == id }?.titleKey
    }

    func key(_ world: TitleWorld, favorite id: String) throws -> String? {
        try world.favoriteRows().first { $0.channelStreamID == id }?.titleKey
    }

    func progressID(_ world: TitleWorld, _ id: String) throws -> PersistentIdentifier {
        try #require(try world.progressRows().first { $0.streamID == id }).persistentModelID
    }

    /// Ändert Zeilen mit einem eigenen Kontext (ein anderer Aktor, iCloud, ein alter Build).
    func edit(_ world: TitleWorld, _ change: (ModelContext) throws -> Void) throws {
        let context = ModelContext(world.container)
        try change(context)
        try context.save()
    }

    /// Setzt die Kennung einer Fortschrittszeile (auch auf `nil` oder `""`): die Setter sind modulintern.
    func setKey(_ world: TitleWorld, progress id: String, _ value: String?) throws {
        try edit(world) { context in
            for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == id { row.titleKey = value }
        }
    }

    /// Eine Welt mit Film „11“ im Katalog und einer Altzeile ohne Kennung.
    func filmWorld() throws -> TitleWorld {
        let world = try TitleWorld()
        try world.channel("11")
        try world.progress("11")
        return world
    }
}

/// Ein Marker, der bei jeder Lesung wechselt: Die Klammer wird nie stabil.
final class NachstempelFlippingMarker: Sendable {
    private let a = UUID(), b = UUID()
    private let count = DeckReadCounter()
    var reader: ChannelFetch.GenerationReader {
        { [self] _, _ in
            count.hit()
            return count.value % 2 == 1 ? a : b
        }
    }
}

/// Sammelt die Werte der Haken (Reihenfolge der Ankunft).
final class NachstempelLog<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []
    func add(_ value: Value) { lock.withLock { items.append(value) } }
    var values: [Value] { lock.withLock { items } }
}
#endif
