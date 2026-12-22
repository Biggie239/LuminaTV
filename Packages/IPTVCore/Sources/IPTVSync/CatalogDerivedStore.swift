import Foundation
import IPTVModels
import Synchronization

/// **Sitzungsspeicher für Werte, die allein aus dem Katalog einer Quelle folgen** (B-972), etwa die Sprungziele der
/// A–Z-Leiste. Ein Eintrag gilt nur unter der Katalog-Revision, unter der er entstand (`CatalogRevision`): Import,
/// Heilung oder Verdrängung machen ihn ungültig, ohne dass jemand daran denken muss.
///
/// Nur im Speicher und gedeckelt; verdrängt wird der am längsten ungenutzte Eintrag.
public final class CatalogDerivedStore<Value: Sendable>: Sendable {
    public struct Key: Hashable, Sendable {
        let sourceID: UUID
        let kind: ChannelKind
        let groupTitle: String?

        public init(sourceID: UUID, kind: ChannelKind, groupTitle: String?) {
            self.sourceID = sourceID
            self.kind = kind
            self.groupTitle = groupTitle
        }
    }

    private struct Entry {
        let value: Value
        let revision: UInt64
        var lastUse: UInt64
    }

    private struct State {
        var entries: [Key: Entry] = [:]
        var clock: UInt64 = 0
    }

    private let state = Mutex(State())
    private let limit: Int

    public init(limit: Int = 32) {
        self.limit = max(1, limit)
    }

    /// Der gespeicherte Wert oder das Ergebnis von `build`. Ändert sich der Katalog **während** des Baus, beginnt er neu,
    /// solange `isWanted` gilt; ein Ergebnis aus zwei Ständen kommt nie zurück.
    ///
    /// Auf einen laufenden Schreiber wird nicht gewartet (ein Programm-Import hält das Tor lange, ohne einen Titel zu
    /// ändern): Der Wert entsteht dann aus dem sichtbaren Stand, wird aber nicht gemerkt. `nil` heißt: nicht mehr
    /// gewünscht, oder `build` ist bei unverändertem Katalog gescheitert.
    public func value(
        for key: Key, isWanted: @Sendable () async -> Bool = { true }, build: @Sendable () async -> Value?
    ) async -> Value? {
        while await isWanted(), !Task.isCancelled {
            let revision = CatalogRevision.shared.value(sourceID: key.sourceID)
            if let stored = stored(key, revision: revision) { return stored }
            let built = await build()
            guard CatalogRevision.shared.value(sourceID: key.sourceID) == revision else { continue }
            guard let built else { return nil }
            if CatalogRevision.isQuiet(revision) { insert(built, for: key, revision: revision) }
            return built
        }
        return nil
    }

    private func stored(_ key: Key, revision: UInt64) -> Value? {
        state.withLock { state in
            guard let entry = state.entries[key], entry.revision == revision else { return nil }
            state.clock += 1
            state.entries[key]?.lastUse = state.clock
            return entry.value
        }
    }

    private func insert(_ value: Value, for key: Key, revision: UInt64) {
        state.withLock { state in
            state.clock += 1
            state.entries[key] = Entry(value: value, revision: revision, lastUse: state.clock)
            guard state.entries.count > limit,
                  let oldest = state.entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key else { return }
            state.entries[oldest] = nil
        }
    }
}
