import Foundation
import SwiftData
import IPTVModels

/// Die Fassung, die ein Titel gemerkt bekommt: Film oder Xtream-Serie über die Stream-Kennung,
/// M3U-Serie über (Gruppe, Serienschlüssel) wie `FavoriteRepository.toggleSeries` (§19 K5).
public enum FavoriteAnchor: Sendable, Equatable {
    case stream(String)
    case series(seriesKey: String, groupTitle: String?)
}

/// Sendable-Wert der gemerkten Fassung eines Titels (`TitleVersionChoice`).
public struct TitleVersionChoiceSnapshot: Sendable, Equatable {
    /// Der Anker der gewählten Fassung: Film oder Xtream-Serie über die Stream-Kennung, M3U-Serie über
    /// (Gruppe, Serienschlüssel) wie `FavoriteChannel` (§19 K5).
    public let anchor: FavoriteAnchor
    public let chosenAt: Date
}

/// Lese- und Schreibzugang zu `TitleVersionChoice` (B-908 P3, Plan 5.2): die zuletzt bewusst gewählte
/// oder gestartete Fassung eines Titels, **je Gerät** (E3, nie über iCloud).
///
/// **Eine Zeile je (Quelle, Art, Kennung), letzter Schreiber gewinnt bewusst** (Async-Tabelle: schnelle
/// Folgewahl). Das Schreiben läuft im Tor der Nutzerdaten mit Lebensdauer-Prüfung der Quelle: Es steht
/// vor oder hinter der Löschsequenz derselben Quelle, nie dazwischen, und eine gelöschte Quelle bekommt
/// keine Zeile (`requireSourceExists`); `ChannelCacheRepository.removeAll` räumt die Tabelle mit.
@ModelActor
public actor TitleVersionChoiceStore {
    public static func make(modelContainer: ModelContainer) -> TitleVersionChoiceStore {
        TitleVersionChoiceStore(modelContainer: modelContainer)
    }

    /// Merkt die Fassung. Doppelte Zeilen (zwei Wahlen im selben Zug) werden auf eine gebracht.
    /// Eine leere Kennung wird nie gemerkt.
    ///
    /// **Der Zeitpunkt der Wahl kommt vom Aufrufer** (`chosenAt`, Plan §21.2): Zwei schnelle Wahlen
    /// können das Tor in vertauschter Reihenfolge erreichen. Geschrieben wird deshalb nur, wenn die
    /// Wahl **jünger** ist als die gespeicherte; eine später eintreffende, ältere Wahl ändert nichts.
    ///
    /// **Unter dem Lese-Tor** (B-908 P4e-1, Nutzerentscheid M2): Ist das Tor zu, schreibt der Schreiber nichts. Das Tor
    /// wird zweimal geprüft — am Anfang und **im exklusiven Schreibabschnitt**, dort gegen die Generation des
    /// Aufrufers (`origin`, Plan §28.17 A4): Ein Merkauftrag, der am besetzten Tor der Quelle wartet, wird nach einem
    /// Umschalten zu→auf nicht wieder gültig. `origin` liest die Vorgabe beim Aufruf, also im Moment der Entstehung.
    public func remember(
        scope: TitleVersionLookup.Scope, anchor: FavoriteAnchor, chosenAt: Date,
        origin: TitleGroupingReadGate.Snapshot = TitleGroupingReadGate.snapshot
    ) async throws {
        guard !scope.titleKey.isEmpty, scope.kind != .live, origin.isOpen, TitleGroupingReadGate.isOpen else { return }
        try await SourceWriteGate.withExclusiveAccess(sourceID: scope.sourceID, on: .syncedUserData) {
            guard TitleGroupingReadGate.snapshot == origin else { return }
            try requireSourceExists(scope.sourceID, in: modelContext)
            let rows = try existing(scope)
            if let newest = rows.first, chosenAt <= newest.chosenAt { return }
            let row = rows.first ?? {
                let created = TitleVersionChoice(sourceID: scope.sourceID, kind: scope.kind, titleKey: scope.titleKey)
                modelContext.insert(created)
                return created
            }()
            for extra in rows.dropFirst() { modelContext.delete(extra) }
            switch anchor {
            case .stream(let streamID):
                row.anchorStreamID = streamID
                row.anchorSeriesKey = nil
                row.anchorGroupTitle = nil
            case .series(let seriesKey, let groupTitle):
                row.anchorStreamID = ""
                row.anchorSeriesKey = seriesKey
                row.anchorGroupTitle = FavoriteRepository.foldedSeriesGroup(groupTitle)
            }
            row.chosenAt = chosenAt
            try modelContext.saveUnlessResetting()
        }
    }

    /// Die gemerkte Fassung, falls vorhanden (jüngste Zeile).
    public func choice(scope: TitleVersionLookup.Scope) throws -> TitleVersionChoiceSnapshot? {
        try Self.latest(scope: scope, in: modelContext)
    }

    /// **Der eine Lesebaustein** (B-908 P4e-1, Plan §28.2): genau ein Abruf, die jüngste Zeile, über den Index
    /// `[sourceID, kindRawValue, titleKey]`. Leser des gruppierten Einstiegs und `choice` nutzen ihn; die
    /// Duplikatbereinigung gehört dem Schreiber (`existing`) und läuft nie beim Lesen.
    static func latest(scope: TitleVersionLookup.Scope, in context: ModelContext) throws -> TitleVersionChoiceSnapshot? {
        guard !scope.titleKey.isEmpty else { return nil }
        let (sourceID, kindRaw, key) = (scope.sourceID, scope.kind.rawValue, scope.titleKey)
        var descriptor = FetchDescriptor<TitleVersionChoice>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.titleKey == key },
            sortBy: [SortDescriptor(\.chosenAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        guard let row = try context.fetch(descriptor).first else { return nil }
        let anchor: FavoriteAnchor = row.anchorSeriesKey.map {
            .series(seriesKey: $0, groupTitle: row.anchorGroupTitle)
        } ?? .stream(row.anchorStreamID)
        return TitleVersionChoiceSnapshot(anchor: anchor, chosenAt: row.chosenAt)
    }

    private func existing(_ scope: TitleVersionLookup.Scope) throws -> [TitleVersionChoice] {
        let (sourceID, kindRaw, key) = (scope.sourceID, scope.kind.rawValue, scope.titleKey)
        return try modelContext.fetch(FetchDescriptor<TitleVersionChoice>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.titleKey == key },
            sortBy: [SortDescriptor(\.chosenAt, order: .reverse)]
        ))
    }
}
