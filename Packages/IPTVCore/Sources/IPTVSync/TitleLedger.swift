import Foundation

/// Ein Wert, den mehrere Duplikate einer Zeile tragen können (B-908 P3, Plan §21.3 D/§21.9).
enum LedgerValue<Value: Hashable & Sendable>: Hashable, Sendable {
    /// Keine Zeile trägt einen Wert.
    case unset
    /// Alle Zeilen, die einen Wert tragen, tragen denselben.
    case value(Value)
    /// Die Duplikate widersprechen einander: „offen“ statt falsch. Ein offener Wert bringt eine Zeile nie
    /// zu einem Titel und nie zu einer Folge.
    case open

    var resolved: Value? {
        if case .value(let value) = self { return value }
        return nil
    }

    var isOpen: Bool { self == .open }

    /// Faltet die gesetzten Werte: keiner → `unset`, genau einer (auch mehrfach) → `value`, mehrere → `open`.
    static func fold(_ values: [Value]) -> LedgerValue {
        let distinct = Set(values)
        switch distinct.count {
        case 0: return .unset
        case 1: return .value(distinct.first!)
        default: return .open
        }
    }
}

/// Staffel und Folge als **zusammengehöriges Paar**.
struct TitleEpisode: Hashable, Sendable {
    let season: Int
    let number: Int
}

/// Eine Fortschrittszeile als Wert (ohne SwiftData), so wie der Hauptbuch-Lauf sie braucht.
struct TitleLedgerRow: Sendable, Equatable {
    var id: UUID = UUID()
    var streamID: String
    var titleKey: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var parentSeriesStreamID: String?
    var finished: Bool = false
    var hiddenFromContinueWatching: Bool = false
    var updatedAt: Date = Date(timeIntervalSince1970: 0)
    var positionSeconds: Double = 0
    var durationSeconds: Double = 0
    /// Die lexikalischen Schnappschuss-Felder der Gleichstandsregel (`WatchProgressRepository.isPreferred`,
    /// zuletzt in der Reihenfolge Anzeigetitel, Serientitel, Container; „nicht gesetzt“ vor „gesetzt“).
    var tieBreakFields: [String] = []
}

/// **Ein Stream des Titels, zusammengefasst über alle seine Duplikate** (CloudKit kann Duplikate
/// erzeugen, Regel 5).
struct TitleLedgerStream: Sendable, Equatable {
    let streamID: String
    /// Der Gewinner über **alle** Duplikate nach der Vorrangregel (nicht nur über die gefilterten).
    let winner: TitleLedgerRow
    let rowIDs: [UUID]
    let titleKey: LedgerValue<String>
    let parentSeriesStreamID: LedgerValue<String>
    /// Staffel und Folge nur aus einem **zusammengehörigen** Beleg (beide Nummern in derselben Zeile):
    /// nie (1, ?) und (?, 2) zu (1, 2) zusammengesetzt. Widerspricht ein gesetzter Teil einer anderen
    /// Zeile dem Paar, ist die Folge offen.
    let episode: LedgerValue<TitleEpisode>
}

/// Das Ergebnis der Auswertung für einen Titel.
struct TitleLedgerResult: Sendable, Equatable {
    /// Mitglieds-Streams, nach Stream-Kennung sortiert.
    let members: [TitleLedgerStream]
    /// Der Titelstand: der jüngste Gewinner unter den Mitglieds-Streams, `nil` ohne Mitglied.
    let authoritative: TitleLedgerRow?
    /// „Gesehen“ auf Titelebene (Nutzerentscheid U4, 2026-11-28): **der jüngste Stand entscheidet**,
    /// wie bei einem einzelnen Stream — eine ältere fertige Fassung macht den Titel nicht gesehen,
    /// wenn ein jüngerer Stand läuft. Ersetzt den Entscheid vom 2026-11-25.
    var seen: Bool { authoritative?.finished ?? false }
    var hiddenFromContinueWatching: Bool { authoritative?.hiddenFromContinueWatching ?? false }
    /// Alle Zeilen aller Duplikate der Mitglieds-Streams: Ziel einer titelweiten Schreibaktion.
    let writeRowIDs: [UUID]
}

/// **K4-Reihenfolge als reine Funktion** (Plan §21.3 D): erst je Stream über alle Duplikate falten,
/// dann zurechnen, dann über die Streams den jüngsten Stand wählen. Kein SwiftData, kein Filter vor
/// der Gewinnerwahl.
enum TitleLedger {
    /// Schritte 2 bis 4: nach Stream gruppieren (ohne Filter), je Stream den Gewinner über alle
    /// Duplikate wählen, Merkmale aus allen Duplikaten falten.
    static func streams(from rows: [TitleLedgerRow]) -> [TitleLedgerStream] {
        Dictionary(grouping: rows, by: \.streamID).map { streamID, duplicates in
            TitleLedgerStream(
                streamID: streamID,
                winner: duplicates.dropFirst().reduce(duplicates[0]) { isPreferred($1, over: $0) ? $1 : $0 },
                rowIDs: duplicates.map(\.id),
                titleKey: .fold(duplicates.compactMap { $0.titleKey.flatMap { $0.isEmpty ? nil : $0 } }),
                parentSeriesStreamID: .fold(
                    duplicates.compactMap { $0.parentSeriesStreamID.flatMap { $0.isEmpty ? nil : $0 } }
                ),
                episode: foldEpisode(duplicates)
            )
        }
        .sorted { $0.streamID < $1.streamID }
    }

    /// Schritte 5 bis 7. `isMember` ist die Zurechnung **je Stream** (Anker und Sperre kennt nur der
    /// Aufrufer, z. B. über `TitleMembership`). Streams mit offener Kennung, offener Elternkennung oder —
    /// bei gefragter Folge — offener oder unbekannter Folge erreichen `isMember` nie.
    static func evaluate(
        streams: [TitleLedgerStream], episode: TitleEpisode?, isMember: (TitleLedgerStream) -> Bool
    ) -> TitleLedgerResult {
        let members = streams.filter { stream in
            if stream.titleKey.isOpen || stream.parentSeriesStreamID.isOpen { return false }
            if let episode, stream.episode != .value(episode) { return false }
            return isMember(stream)
        }
        let authoritative = members.dropFirst().reduce(members.first?.winner) { current, stream in
            guard let current else { return stream.winner }
            return isPreferred(stream.winner, over: current) ? stream.winner : current
        }
        return TitleLedgerResult(
            members: members, authoritative: authoritative, writeRowIDs: members.flatMap(\.rowIDs)
        )
    }

    /// Die Vorrangregel von `WatchProgressRepository.isPreferred` auf Werten: jüngerer Zeitstempel,
    /// dann ausgeblendet, dann fertig, dann größere Position, dann größere Dauer, dann die
    /// lexikalischen Felder.
    static func isPreferred(_ candidate: TitleLedgerRow, over current: TitleLedgerRow) -> Bool {
        if candidate.updatedAt != current.updatedAt { return candidate.updatedAt > current.updatedAt }
        if candidate.hiddenFromContinueWatching != current.hiddenFromContinueWatching {
            return candidate.hiddenFromContinueWatching
        }
        if candidate.finished != current.finished { return candidate.finished }
        let (candidatePosition, currentPosition) = (position(candidate), position(current))
        if candidatePosition != currentPosition { return candidatePosition > currentPosition }
        let (candidateDuration, currentDuration) = (duration(candidate), duration(current))
        if candidateDuration != currentDuration { return candidateDuration > currentDuration }
        guard let differing = zip(candidate.tieBreakFields, current.tieBreakFields).first(where: { $0 != $1 })
        else { return false }
        return differing.0 > differing.1
    }

    private static func position(_ row: TitleLedgerRow) -> Double {
        row.positionSeconds.isFinite ? max(row.positionSeconds, 0) : 0
    }

    private static func duration(_ row: TitleLedgerRow) -> Double {
        row.durationSeconds.isFinite && row.durationSeconds > 0 ? row.durationSeconds : 0
    }

    private static func foldEpisode(_ duplicates: [TitleLedgerRow]) -> LedgerValue<TitleEpisode> {
        let pairs = duplicates.compactMap { row -> TitleEpisode? in
            guard let season = row.seasonNumber, let number = row.episodeNumber else { return nil }
            return TitleEpisode(season: season, number: number)
        }
        let folded = LedgerValue.fold(pairs)
        guard case .value(let pair) = folded else { return folded }
        // Ein einzeln gesetzter Teil, der dem Paar widerspricht, macht die Folge offen.
        for row in duplicates {
            if let season = row.seasonNumber, season != pair.season { return .open }
            if let number = row.episodeNumber, number != pair.number { return .open }
        }
        return folded
    }
}
