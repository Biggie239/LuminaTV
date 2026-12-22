import Foundation
import IPTVModels

/// Ein Merkmal einer Quelle (oder einer Playlist bei den Anbieter-Merkmalen), das unabhängig von den
/// übrigen entschieden wird (Plan §3.2 Punkt 3 und 5).
public enum EPGAttribute: String, Sendable, CaseIterable, Hashable {
    case name, address, enabled, interval, order, providerEnabled, providerInterval
}

/// **Der Zustand der EPG-Quellen-Liste als reine Funktion der Menge aller Änderungszeilen**
/// (B-905, Plan §3.2).
///
/// Die Funktion kennt weder Ankunftsreihenfolge noch Uhr des Lesers noch die Art, wie CloudKit
/// zusammenführt: Dieselbe Menge ergibt auf jedem Gerät dasselbe Ergebnis. Die Regeln:
///
/// 1. Eine Quelle existiert, wenn es zu ihrer `entryID` eine `create`- oder `adopt`-Zeile gibt.
/// 2. **Löschung gewinnt immer:** Gibt es eine `delete`-Zeile, gilt die Quelle als gelöscht — gleich
///    was sonst vorliegt oder später eintrifft.
/// 3. Je Merkmal gilt die Zeile mit dem höchsten `(counter, createdAt, changeID)`. Die Ausgangswerte
///    aus `create` und `adopt` zählen immer als Zähler 0.
/// 4. Eine ausdrückliche Änderung (Zähler ≥ 1) schlägt damit jeden Ausgangswert, auch den eines
///    Geräts mit falsch gehender Uhr. Die Uhr entscheidet nur zwischen zwei echten gleichzeitigen
///    Änderungen desselben Merkmals mit gleich vielen Vorgängern; welche gewinnt, ist überall gleich.
/// 5. Verschiedene Merkmale stören sich nicht.
/// 6. Übernommen ist eine Playlist, sobald es eine `adopt`-Zeile mit ihrer Kennung gibt, auch wenn die
///    Quelle gelöscht ist.
/// 7. Reihenfolge `(sortIndex, entryID)`; **wirksam** sind die ersten fünf eingeschalteten, nicht
///    gelöschten Quellen dieser Ordnung.
/// 8. Unbekannte Arten und Zeilen ohne ihren Wert werden übersprungen; doppelte `changeID` zählen einmal.
///
/// **Kein Lesedeckel.** Die Funktion sieht, was ihr gegeben wird; das Repository liest deshalb immer
/// **alle** Zeilen (Plan §3.2 Punkt 10) — sonst könnte eine Löschzeile außerhalb der Auswahl liegen und
/// eine gelöschte Quelle wieder auftauchen.
public struct EPGSettings: Sendable, Equatable {
    /// Höchstens so viele Quellen sind gleichzeitig wirksam (E4).
    public static let maxEffectiveSources = 5

    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: UUID { entryID }
        public let entryID: UUID
        public let name: String
        /// Die Fassung der geltenden Adresse; `nil`, wenn keine Zeile eine nennt.
        public let addressVersionID: UUID?
        /// `true`, wenn die geltende Adresse ein Ausgangswert (Zähler 0) ist, also aus `create`/`adopt`.
        public let addressIsInitialValue: Bool
        /// Alle Fassungen, die `create`- und `adopt`-Zeilen dieser Quelle als Ausgangswert nennen.
        public let initialAddressVersionIDs: [UUID]
        public let isEnabled: Bool
        /// Stunden; 0 heißt „Nur von Hand“; `nil` heißt: nie ausdrücklich gesetzt (Vorgabe).
        public let intervalHours: Int?
        public let sortIndex: Int
        public let isDeleted: Bool
        public let isEffective: Bool
        /// Bei übernommenen Quellen die Playlist, deren Altfeld übernommen wurde.
        public let legacyPlaylistSourceID: UUID?

        /// **Welche lokal vorhandene Fassung diese Quelle heute nutzt** (Plan §3.3): die der geltenden
        /// `address`-Zeile. Fehlt sie lokal und ist die geltende Zeile ein Ausgangswert, genügt jede
        /// lokal vorhandene Fassung eines Ausgangswerts derselben Quelle — zwei parallel übernehmende
        /// Geräte bleiben so ohne Wartezeit arbeitsfähig. Sonst `nil` („Adresse fehlt auf diesem Gerät“).
        public func resolvableAddressVersion(localVersions: Set<UUID>) -> UUID? {
            if let version = addressVersionID, localVersions.contains(version) { return version }
            guard addressIsInitialValue else { return nil }
            return initialAddressVersionIDs.first { localVersions.contains($0) }
        }
    }

    /// Alle bekannten Quellen (auch gelöschte), geordnet nach `(sortIndex, entryID)`.
    public let entries: [Entry]
    /// Jede `entryID` mit einer `delete`-Zeile — auch wenn deren `create` noch nicht eingetroffen ist.
    public let deletedEntryIDs: Set<UUID>
    public let adoptedPlaylistIDs: Set<UUID>
    /// Der ausdrücklich gesetzte Anbieter-Schalter je Playlist; fehlt der Eintrag, gilt die Vorgabe.
    public let providerEnabledByPlaylist: [UUID: Bool]
    public let providerIntervalByPlaylist: [UUID: Int]
    /// Wie viele Zeilen das Ergebnis gebildet haben (für die Protokollierung großer Mengen).
    public let rowCount: Int

    struct CounterKey: Hashable, Sendable {
        let entryID: UUID
        let attribute: EPGAttribute
    }
    let counters: [CounterKey: Int]

    public var liveEntries: [Entry] { entries.filter { !$0.isDeleted } }
    public var effectiveEntries: [Entry] { entries.filter(\.isEffective) }

    public func entry(_ entryID: UUID) -> Entry? { entries.first { $0.entryID == entryID } }

    /// Der Anbieter-Schalter einer Playlist: der Wert der geltenden `providerEnabled`-Zeile. Fehlt sie,
    /// gilt die Vorgabe — aus, solange zu dieser Playlist eine nicht gelöschte übernommene Quelle
    /// existiert, sonst an.
    public func providerIsEnabled(playlist: UUID) -> Bool {
        if let explicit = providerEnabledByPlaylist[playlist] { return explicit }
        return !entries.contains { !$0.isDeleted && $0.legacyPlaylistSourceID == playlist }
    }

    /// Der Zähler für eine neue ausdrückliche Änderung: 1 + der höchste Zähler, den diese Menge für das
    /// Merkmal dieser Quelle kennt.
    public func nextCounter(entryID: UUID, attribute: EPGAttribute) -> Int {
        (counters[CounterKey(entryID: entryID, attribute: attribute)] ?? 0) + 1
    }

    // MARK: - fold

    private struct Best<Value> {
        let counter: Int
        let createdAt: Date
        let changeID: UUID
        let value: Value
        let isInitial: Bool
    }

    private static func offer<Value>(
        _ slot: inout Best<Value>?, value: Value, counter: Int, row: EPGChangeRow, isInitial: Bool
    ) {
        let candidate = Best(
            counter: counter, createdAt: row.createdAt, changeID: row.changeID,
            value: value, isInitial: isInitial
        )
        guard let current = slot else {
            slot = candidate
            return
        }
        if beats(candidate, current) { slot = candidate }
    }

    private static func beats<Value>(_ lhs: Best<Value>, _ rhs: Best<Value>) -> Bool {
        if lhs.counter != rhs.counter { return lhs.counter > rhs.counter }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return epgUUIDPrecedes(rhs.changeID, lhs.changeID)
    }

    private struct Accumulator {
        var exists = false
        var name: Best<String>?
        var address: Best<UUID>?
        var enabled: Best<Bool>?
        var interval: Best<Int>?
        var order: Best<Int>?
        var legacyPlaylist: Best<UUID>?
        var initialVersions: Set<UUID> = []
    }

    /// Bildet den Zustand aus der Menge der Zeilen.
    ///
    /// - Parameter livePlaylistIDs: Wenn gegeben, wirken Anbieter-Zeilen nur für diese Playlists
    ///   (A18: Eine Anbieter-Zeile, die nach dem Löschen ihrer Playlist eintrifft, bleibt ohne Wirkung).
    ///   `nil` filtert nicht.
    public static func fold(
        _ rows: some Sequence<EPGChangeRow>,
        livePlaylistIDs: Set<UUID>? = nil
    ) -> EPGSettings {
        // Doppelte `changeID` zählen einmal. Gleiche Zeile heißt gleicher Inhalt; für den (nicht
        // vorgesehenen) Fall abweichender Inhalte entscheidet eine feste Ordnung statt der Ankunft.
        var unique: [UUID: EPGChangeRow] = [:]
        for row in rows {
            if let known = unique[row.changeID] {
                if row.canonicalKey > known.canonicalKey { unique[row.changeID] = row }
            } else {
                unique[row.changeID] = row
            }
        }
        var folder = Folder(livePlaylistIDs: livePlaylistIDs)
        for row in unique.values { folder.apply(row) }
        return folder.build(rowCount: unique.count)
    }

    /// Sammelt die Zeilen, ohne von ihrer Reihenfolge abzuhängen: je Merkmal gewinnt die beste Zeile,
    /// Mengen wachsen nur.
    private struct Folder {
        let livePlaylistIDs: Set<UUID>?
        var accumulators: [UUID: Accumulator] = [:]
        var deleted = Set<UUID>()
        var adopted = Set<UUID>()
        var providerEnabled: [UUID: Best<Bool>] = [:]
        var providerInterval: [UUID: Best<Int>] = [:]
        var counters: [CounterKey: Int] = [:]

        init(livePlaylistIDs: Set<UUID>?) { self.livePlaylistIDs = livePlaylistIDs }

        mutating func apply(_ row: EPGChangeRow) {
            guard let kind = row.kind else { return }
            switch kind {
            case .create, .adopt: applyInitial(row, isAdoption: kind == .adopt)
            case .name, .address, .enabled, .interval, .order: applyChange(row, kind)
            case .delete: deleted.insert(row.entryID)
            case .providerEnabled, .providerInterval: applyProvider(row, kind)
            }
        }

        private mutating func raiseCounter(_ row: EPGChangeRow, _ attribute: EPGAttribute) {
            let key = CounterKey(entryID: row.entryID, attribute: attribute)
            counters[key] = max(counters[key] ?? 0, row.counter)
        }

        /// `create` und `adopt`: Ausgangswerte, immer Zähler 0.
        private mutating func applyInitial(_ row: EPGChangeRow, isAdoption: Bool) {
            var acc = accumulators[row.entryID] ?? Accumulator()
            acc.exists = true
            if let name = row.displayName { offer(&acc.name, value: name, counter: 0, row: row, isInitial: true) }
            if let version = row.addressVersionID {
                offer(&acc.address, value: version, counter: 0, row: row, isInitial: true)
                acc.initialVersions.insert(version)
            }
            if let flag = row.flag { offer(&acc.enabled, value: flag, counter: 0, row: row, isInitial: true) }
            if let hours = row.intervalHours { offer(&acc.interval, value: hours, counter: 0, row: row, isInitial: true) }
            if let index = row.sortIndex { offer(&acc.order, value: index, counter: 0, row: row, isInitial: true) }
            if isAdoption, let legacy = row.legacyPlaylistSourceID {
                adopted.insert(legacy)
                offer(&acc.legacyPlaylist, value: legacy, counter: 0, row: row, isInitial: true)
            }
            accumulators[row.entryID] = acc
        }

        private mutating func applyChange(_ row: EPGChangeRow, _ kind: EPGChangeKind) {
            var acc = accumulators[row.entryID] ?? Accumulator()
            switch kind {
            case .name:
                raiseCounter(row, .name)
                if let value = row.displayName { offer(&acc.name, value: value, counter: row.counter, row: row, isInitial: false) }
            case .address:
                raiseCounter(row, .address)
                if let value = row.addressVersionID { offer(&acc.address, value: value, counter: row.counter, row: row, isInitial: false) }
            case .enabled:
                raiseCounter(row, .enabled)
                if let value = row.flag { offer(&acc.enabled, value: value, counter: row.counter, row: row, isInitial: false) }
            case .interval:
                raiseCounter(row, .interval)
                if let value = row.intervalHours { offer(&acc.interval, value: value, counter: row.counter, row: row, isInitial: false) }
            default:
                raiseCounter(row, .order)
                if let value = row.sortIndex { offer(&acc.order, value: value, counter: row.counter, row: row, isInitial: false) }
            }
            accumulators[row.entryID] = acc
        }

        private mutating func applyProvider(_ row: EPGChangeRow, _ kind: EPGChangeKind) {
            raiseCounter(row, kind == .providerEnabled ? .providerEnabled : .providerInterval)
            guard livePlaylistIDs?.contains(row.entryID) ?? true else { return }
            if kind == .providerEnabled, let flag = row.flag {
                offer(&providerEnabled[row.entryID], value: flag, counter: row.counter, row: row, isInitial: false)
            } else if kind == .providerInterval, let hours = row.intervalHours {
                offer(&providerInterval[row.entryID], value: hours, counter: row.counter, row: row, isInitial: false)
            }
        }

        func build(rowCount: Int) -> EPGSettings {
            // Quellen, deren Zeilen eingetroffen sind, ohne dass `create`/`adopt` da ist, existieren nicht.
            var drafts = accumulators.filter { $0.value.exists }.map { (id: $0.key, acc: $0.value) }
            drafts.sort { lhs, rhs in
                let left = lhs.acc.order?.value ?? Int.max
                let right = rhs.acc.order?.value ?? Int.max
                if left != right { return left < right }
                return epgUUIDPrecedes(lhs.id, rhs.id)
            }
            var effectiveCount = 0
            var entries: [Entry] = []
            entries.reserveCapacity(drafts.count)
            for draft in drafts {
                let acc = draft.acc
                let isDeleted = deleted.contains(draft.id)
                let isEnabled = acc.enabled?.value ?? true
                let isEffective = !isDeleted && isEnabled && effectiveCount < EPGSettings.maxEffectiveSources
                if isEffective { effectiveCount += 1 }
                entries.append(Entry(
                    entryID: draft.id,
                    name: acc.name?.value ?? "",
                    addressVersionID: acc.address?.value,
                    addressIsInitialValue: acc.address?.isInitial ?? false,
                    initialAddressVersionIDs: acc.initialVersions.sorted(by: epgUUIDPrecedes),
                    isEnabled: isEnabled,
                    intervalHours: acc.interval?.value,
                    sortIndex: acc.order?.value ?? Int.max,
                    isDeleted: isDeleted,
                    isEffective: isEffective,
                    legacyPlaylistSourceID: acc.legacyPlaylist?.value
                ))
            }
            return EPGSettings(
                entries: entries,
                deletedEntryIDs: deleted,
                adoptedPlaylistIDs: adopted,
                providerEnabledByPlaylist: providerEnabled.mapValues(\.value),
                providerIntervalByPlaylist: providerInterval.mapValues(\.value),
                rowCount: rowCount,
                counters: counters
            )
        }
    }
}
