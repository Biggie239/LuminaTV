import Foundation
import IPTVModels

/// Werttyp-Abbild einer `EPGSourceChange`-Zeile (B-905). `EPGSettings.fold` arbeitet auf diesem Typ:
/// `@Model`-Objekte sind nicht `Sendable` und dürfen den Aktor des Repositories nicht verlassen.
public struct EPGChangeRow: Sendable, Equatable, Hashable {
    public var changeID: UUID
    public var entryID: UUID
    public var kindRaw: String
    public var counter: Int
    public var createdAt: Date
    public var displayName: String?
    public var addressVersionID: UUID?
    public var flag: Bool?
    public var intervalHours: Int?
    public var sortIndex: Int?
    public var legacyPlaylistSourceID: UUID?

    public init(
        changeID: UUID = UUID(),
        entryID: UUID,
        kindRaw: String,
        counter: Int,
        createdAt: Date,
        displayName: String? = nil,
        addressVersionID: UUID? = nil,
        flag: Bool? = nil,
        intervalHours: Int? = nil,
        sortIndex: Int? = nil,
        legacyPlaylistSourceID: UUID? = nil
    ) {
        self.changeID = changeID
        self.entryID = entryID
        self.kindRaw = kindRaw
        self.counter = counter
        self.createdAt = createdAt
        self.displayName = displayName
        self.addressVersionID = addressVersionID
        self.flag = flag
        self.intervalHours = intervalHours
        self.sortIndex = sortIndex
        self.legacyPlaylistSourceID = legacyPlaylistSourceID
    }

    public init(_ model: EPGSourceChange) {
        self.init(
            changeID: model.changeID, entryID: model.entryID, kindRaw: model.kindRaw,
            counter: model.counter, createdAt: model.createdAt, displayName: model.displayName,
            addressVersionID: model.addressVersionID, flag: model.flag,
            intervalHours: model.intervalHours, sortIndex: model.sortIndex,
            legacyPlaylistSourceID: model.legacyPlaylistSourceID
        )
    }

    public init(
        kind: EPGChangeKind,
        entryID: UUID,
        counter: Int,
        createdAt: Date,
        displayName: String? = nil,
        addressVersionID: UUID? = nil,
        flag: Bool? = nil,
        intervalHours: Int? = nil,
        sortIndex: Int? = nil,
        legacyPlaylistSourceID: UUID? = nil
    ) {
        self.init(
            entryID: entryID, kindRaw: kind.rawValue, counter: counter, createdAt: createdAt,
            displayName: displayName, addressVersionID: addressVersionID, flag: flag,
            intervalHours: intervalHours, sortIndex: sortIndex,
            legacyPlaylistSourceID: legacyPlaylistSourceID
        )
    }

    public var kind: EPGChangeKind? { EPGChangeKind(rawValue: kindRaw) }

    /// **Feste kanonische Ordnung über ALLE Felder.** Tragen zwei Zeilen dieselbe `changeID` bei
    /// abweichendem Inhalt (nicht vorgesehen, aber möglich durch einen Fehler oder eine fremde App-
    /// Version), entscheidet dieser Schlüssel — nicht die Ankunftsreihenfolge. Jedes Feld geht ein,
    /// auch sein Fehlen; so bleibt das Ergebnis eine Funktion der Menge.
    var canonicalKey: String {
        [
            String(counter), String(createdAt.timeIntervalSinceReferenceDate.bitPattern, radix: 16),
            kindRaw, entryID.uuidString,
            displayName.map { "1" + $0 } ?? "0",
            addressVersionID?.uuidString ?? "-",
            flag.map { $0 ? "T" : "F" } ?? "-",
            intervalHours.map(String.init) ?? "-",
            sortIndex.map(String.init) ?? "-",
            legacyPlaylistSourceID?.uuidString ?? "-"
        ].joined(separator: "\u{1F}")
    }

    /// Neue Modellzeile mit denselben Werten — der einzige Weg, auf dem Zeilen entstehen.
    func makeModel() -> EPGSourceChange {
        EPGSourceChange(
            changeID: changeID, entryID: entryID, kindRaw: kindRaw, counter: counter,
            createdAt: createdAt, displayName: displayName, addressVersionID: addressVersionID,
            flag: flag, intervalHours: intervalHours, sortIndex: sortIndex,
            legacyPlaylistSourceID: legacyPlaylistSourceID
        )
    }
}

/// Totale Ordnung auf Kennungen, ohne `Comparable` an `UUID` vorauszusetzen: lexikografisch über die
/// 16 Bytes. Für die Entscheidung „welche Zeile gewinnt" und die Quellen-Reihenfolge — beides muss auf
/// allen Geräten dasselbe Ergebnis liefern.
func epgUUIDPrecedes(_ lhs: UUID, _ rhs: UUID) -> Bool {
    withUnsafeBytes(of: lhs.uuid) { left in
        withUnsafeBytes(of: rhs.uuid) { right in
            left.lexicographicallyPrecedes(right)
        }
    }
}
