import Foundation
import SwiftData
import IPTVModels

/// **Der Titelstand-Leser** (B-908 P4b, Plan §25.2 mit den Korrekturen T6/T7): der jüngste Stand des Titels, den
/// ein Aufrufer geöffnet hat — über alle seine Fassungen.
///
/// Reihenfolge:
/// 1. **Gate, Schalter und „alles gesperrt“ zuerst:** zu heißt `.own`, ohne Abfrage.
/// 2. **Gezielt suchen statt Rangdeckel (T6):** Die Fassungen des Titels ermittelt derselbe Weg wie beim Deck-
///    Leser (`titleVersionDeck`: eine `LockedRead`-Klammer, Stempel davor und danach, höchstens 24, nur streng freie
///    Fassungen mit derselben Kennung, gebündelt über `TitleAnchorCatalog`). Ein Klammerfehler, ein fehlender Anker
///    oder ein uneindeutiger Titel ergibt `.own`. Gibt es außer der eigenen keine Fassung, ist das Ergebnis `.own`
///    — ohne Fortschrittsabruf (Schnellweg).
/// 3. **Nur die Fortschrittszeilen dieser Stream-IDs** (Quelle und Art), gefaltet mit `TitleLedger.streams`,
///    zugerechnet über `TitleMembership` und ausgewertet mit `TitleLedger.evaluate`. Einen Rangdeckel gibt es
///    nicht; ein älterer, passender Stand wird auch hinter beliebig vielen jüngeren Ständen anderer Titel gefunden.
///
/// **Fehler:** Nur der Abruf der Fortschrittszeilen wirft. Eine Sperre ist nie der Grund für einen Stand: Der
/// fremde Stand stammt ausschließlich aus Fassungen, die das strenge Urteil des Tors ebenfalls freigäbe (E4).
extension ChannelCacheRepository {
    public func titleStand(
        entry: TitleEntryRef, locks: ContentLockSnapshot, userEnabled: Bool
    ) throws -> TitleStandReading {
        try titleStand(entry: entry, locks: locks, userEnabled: userEnabled, probe: StandReadProbe())
    }

    /// Prüfnähte (nur Tests): die des Deck-Lesers plus ein Haken am Abruf der Fortschrittszeilen.
    struct StandReadProbe {
        var deck = DeckReadProbe()
        var progressFetched: (@Sendable () -> Void)?
    }

    func titleStand(
        entry: TitleEntryRef, locks: ContentLockSnapshot, userEnabled: Bool, probe: StandReadProbe
    ) throws -> TitleStandReading {
        guard TitleGroupingReadGate.isOpen, userEnabled else { return .own }
        // Wächter (B-908 P4c-1, §26.2): Ein Einstieg, der kein Film ist, hat keinen Titelstand — ohne Abfrage.
        guard entry.isFilm else { return .own }
        if case .lockEverything = locks { return .own }
        let interval = TitleStandSignpost.begin("TitleStandRead")
        defer { TitleStandSignpost.end(interval) }
        let deck: TitleVersionDeck
        do {
            let result = try titleVersionDeck(entry: entry, locks: locks, userEnabled: userEnabled, probe: probe.deck)
            guard let found = result.deck, found.versions.count > 1 else { return .own }
            deck = found
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Ein Klammerfehler (auch ein unsteter Marker) ist nie ein Stand.
            return .own
        }
        let rows = try Self.progressRows(
            streamIDs: deck.versions.map(\.streamID), sourceID: entry.sourceID, kind: entry.kind, context: modelContext
        )
        probe.progressFetched?()
        var enforcing = false
        if case .enforced = locks { enforcing = true }
        return Self.evaluateStand(rows: rows, deck: deck, entry: entry, enforcing: enforcing)
    }

    private static func progressRows(
        streamIDs: [String], sourceID: UUID, kind: ChannelKind, context: ModelContext
    ) throws -> [TitleLedgerRow] {
        let kindRaw = kind.rawValue
        var result: [TitleLedgerRow] = []
        var index = 0
        while index < streamIDs.count {
            try Task.checkCancellation()
            let chunk = Array(streamIDs[index..<min(index + TitleAnchorCatalog.chunkSize, streamIDs.count)])
            var descriptor = FetchDescriptor<WatchProgress>(
                predicate: #Predicate<WatchProgress> {
                    chunk.contains($0.streamID) && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                }
            )
            descriptor.includePendingChanges = false
            result += try context.fetch(descriptor).map(ledgerRow)
            index += TitleAnchorCatalog.chunkSize
        }
        return result
    }

    private static func evaluateStand(
        rows: [TitleLedgerRow], deck: TitleVersionDeck, entry: TitleEntryRef, enforcing: Bool
    ) -> TitleStandReading {
        let titleKey = deck.scope.titleKey
        let streams = TitleLedger.streams(from: rows)
        // Die Fassungen des Decks sind streng frei und tragen dieselbe Kennung: Der Anker ist je Stream bestätigt.
        // B-955: Eine fremde Fassung zählt nur, wenn ihre ausgegebene jüngste Zeile die Identität selbst trägt.
        let result = TitleLedger.evaluate(streams: streams, episode: nil) { stream in
            guard stream.streamID == entry.channelStreamID || filmWinnerCarriesIdentity(stream) else { return false }
            return TitleMembership.titleKey(
                rowKey: stream.titleKey.resolved, anchor: .present(key: titleKey, free: true), enforcing: enforcing
            ) == titleKey
        }
        guard let winner = result.authoritative, winner.streamID != entry.channelStreamID else { return .own }
        if winner.finished { return TitleStandReading(title: .seen, ownSnapshot: nil) }
        // Wie `WatchProgressRepository.progress`: „fertig“ ist kein Fortsetzpunkt.
        let own = streams.first { $0.streamID == entry.channelStreamID }.flatMap { $0.winner.finished ? nil : $0.winner }
        return TitleStandReading(
            title: .foreign(snapshot(winner, entry: entry)), ownSnapshot: own.map { snapshot($0, entry: entry) }
        )
    }

    /// **Der ausgegebene Wert trägt seine Identität selbst** (B-955, wie P5d-2 #898, „streng“, Nutzerentscheid
    /// 2026-12-06). Der Gewinner eines Streams ist die jüngste Zeile über alle Duplikate, Kennung und Elternserie sind
    /// dagegen über **alle** Duplikate gefaltet. Liefert ein älteres, gestempeltes Duplikat die Kennung einer jüngeren,
    /// ungestempelten Zeile (etwa nach einer neu vergebenen Filmkennung des Anbieters), fällt der ganze Stream heraus:
    /// Der Stand, der ausgegeben würde, gehört dem Titel nicht nachweislich. Verlangt ist Gleichheit mit den gefalteten
    /// Werten; ein durchgehend ungestempelter Stream bleibt so über den bestätigten Anker zurechenbar (K1). Die eigene
    /// Fassung des Einstiegs prüft der Aufrufer nicht: Ihr Stand ist ohnehin der eigene.
    static func filmWinnerCarriesIdentity(_ stream: TitleLedgerStream) -> Bool {
        func normalized(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        return normalized(stream.winner.titleKey) == stream.titleKey.resolved
            && normalized(stream.winner.parentSeriesStreamID) == stream.parentSeriesStreamID.resolved
    }

    private static func snapshot(_ row: TitleLedgerRow, entry: TitleEntryRef) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: row.streamID, sourceID: entry.sourceID, kind: entry.kind, positionSeconds: row.positionSeconds,
            durationSeconds: row.durationSeconds, updatedAt: row.updatedAt, finished: row.finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    /// Die lexikalischen Felder der Gleichstandsregel wie in `WatchProgressRepository` („nicht gesetzt“ vor „gesetzt“).
    static func ledgerRow(_ row: WatchProgress) -> TitleLedgerRow {
        TitleLedgerRow(
            id: row.id, streamID: row.streamID, titleKey: row.titleKey, seasonNumber: row.seasonNumber,
            episodeNumber: row.episodeNumber, parentSeriesStreamID: row.parentSeriesStreamID, finished: row.finished,
            hiddenFromContinueWatching: row.hiddenFromContinueWatching, updatedAt: row.updatedAt,
            positionSeconds: row.positionSeconds, durationSeconds: row.durationSeconds,
            tieBreakFields: [row.displayTitle, row.episodeSeriesTitle, row.containerExtension].map {
                $0.map { "1\($0)" } ?? "0"
            }
        )
    }
}
