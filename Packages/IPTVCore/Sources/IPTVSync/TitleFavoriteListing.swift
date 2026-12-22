import Foundation
import IPTVModels

/// **Die Favoriten-Liste mit einem Eintrag je Titel** (B-908 P6-3a, Plan §30.b C): Mehrere Favoriten-Zeilen derselben
/// Titelkennung (Fassungen) erscheinen als **ein** Eintrag. Dieser Teil ist rein: er kennt weder Speicher noch Uhr, nur
/// Zeilen und die Identität, die ihm der Leser (`ChannelCacheRepository.favoriteTitleListing`) je Zeile mitgibt.
///
/// - **Vertreter** ist das Mitglied mit dem frühesten `addedAt`; dasselbe Datum bestimmt die Position. Die Liste bleibt
///   „zuletzt favorisiert zuerst“.
/// - **Mitglied** kann nur eine Zeile mit Identität sein (streng frei, Kategorie gelistet, eindeutige Kennung, gespeicherte
///   Kennung leer oder gleich — die Regel des Decks, nicht eine zweite). Jede andere Zeile ist ein **eigener Eintrag ohne
///   Identität** mit dem heutigen Verhalten; sie hat genau ein Mitglied, ihren Vertreter.
/// - **Eine Lesung ohne Marke ist nie gebündelt:** `Reading` hat genau zwei Bauwege (`bundled`, `unbundled`) und keinen
///   offenen Initializer. `unbundled` faltet selbst aus den Zeilen ohne Identität, damit ein Weg, der sie versehentlich
///   mitgibt, sie nicht durchreichen kann.
public enum TitleFavoriteListing {
    /// Eine Favoriten-Zeile, wie sie die Liste braucht.
    public struct Row: Sendable, Equatable {
        public let id: UUID
        public let anchor: FavoriteAnchor
        public let storedTitleKey: String?
        public let addedAt: Date

        public init(id: UUID, anchor: FavoriteAnchor, storedTitleKey: String?, addedAt: Date) {
            self.id = id
            self.anchor = anchor
            self.storedTitleKey = storedTitleKey
            self.addedAt = addedAt
        }
    }

    /// Die Form einer Fassung: Stream-Kennung (Film, Xtream-Serie) oder Verzeichnisidentität (M3U-Serie). Ein verschmolzener
    /// Serien-Eintrag hat Mitglieder in beiden Formen (zwei Decks, getrennte Löschmengen).
    public enum EntryForm: Sendable, Hashable { case stream, directory }

    /// Eine Favoritenzeile auf einer **entfernten** Fassung (Anker ohne Katalogzeile) mit der Kennung des Titels. Sie ist nur
    /// Mitglied, wenn ihre Form einen Ursprung hat: ein gezeigtes Mitglied der Form oder `fallback`, die erste freie, gelistete
    /// Fassung der Form (sonst `nil`: dann ist sie kein Mitglied, F-2).
    public struct Removed: Sendable, Equatable {
        public let row: Row
        public let identity: TitleListIdentity
        public let form: EntryForm
        public let fallback: FavoriteAnchor?

        public init(row: Row, identity: TitleListIdentity, form: EntryForm, fallback: FavoriteAnchor?) {
            self.row = row
            self.identity = identity
            self.form = form
            self.fallback = fallback
        }
    }

    /// Eine Karte der Liste.
    public struct Entry: Sendable, Equatable {
        /// Die Fassung, die die Karte zeigt (und die ein Tipp oder ein Entfernen als Ursprung nimmt).
        public let representative: FavoriteAnchor
        /// `nil` heißt eigene Karte auf dem Basisweg.
        public let identity: TitleListIdentity?
        /// Die Zeilen des Titels, der Vertreter zuerst. Ohne Identität genau eine.
        public let memberIDs: [UUID]
        /// Das Datum, das die Position bestimmt: bei einem Titel das früheste `addedAt` der Mitglieder.
        public let sortDate: Date
        /// **Der Ursprung je Form** (B-908 P6-7c-1a, Plan §30.q.1 C, F-2): die **vorhandene** Fassung, auf die ein Tipp oder ein
        /// Entfernen wirkt — erstes gezeigtes Mitglied der Form, sonst die erste freie, gelistete Fassung der Form. Nie eine
        /// entfernte Zeile. Eine Form ohne Ursprung hat keine Mitglieder.
        public let origins: [EntryForm: FavoriteAnchor]
        /// Ob der Vertreter eine eigene Favoritenzeile hat. `false`: Der Titel besteht nur über entfernte Fassungen; der Vertreter ist
        /// die erste freie Fassung (und `memberIDs` beginnt nicht mit seiner Zeile).
        public let representativeIsMember: Bool

        public init(
            representative: FavoriteAnchor, identity: TitleListIdentity?, memberIDs: [UUID], sortDate: Date,
            origins: [EntryForm: FavoriteAnchor] = [:], representativeIsMember: Bool = true
        ) {
            self.representative = representative
            self.identity = identity
            self.memberIDs = memberIDs
            self.sortDate = sortDate
            self.origins = origins
            self.representativeIsMember = representativeIsMember
        }
    }

    /// Das Ergebnis einer Lesung.
    public struct Reading: Sendable, Equatable {
        public let entries: [Entry]
        public let channels: [CachedChannelSnapshot]
        public let series: [CachedSeriesSnapshot]
        /// Die Generation der Klammer, aus der die Identitäten stammen; `nil` ohne Bündelung.
        public let generation: UUID?
        /// Die in derselben Klammer gelesene Menge ausgeblendeter Kategorien. **Nur eine gebündelte Lesung hat eine Marke.**
        public let hiddenMark: Set<HiddenGroupKey>?

        private init(
            entries: [Entry], channels: [CachedChannelSnapshot], series: [CachedSeriesSnapshot],
            generation: UUID?, hiddenMark: Set<HiddenGroupKey>?
        ) {
            self.entries = entries
            self.channels = channels
            self.series = series
            self.generation = generation
            self.hiddenMark = hiddenMark
        }

        /// Gebündelt: Die Identitäten stammen aus einer Klammer, deren Marke mitreist. Die Marke ist Pflicht.
        public static func bundled(
            entries: [Entry], channels: [CachedChannelSnapshot], series: [CachedSeriesSnapshot],
            generation: UUID?, hiddenMark: Set<HiddenGroupKey>
        ) -> Reading {
            Reading(entries: entries, channels: channels, series: series, generation: generation, hiddenMark: hiddenMark)
        }

        /// Ungebündelt: **aus den Zeilen gefaltet, ganz ohne Identität**, und ohne Marke. Der Bauweg nimmt absichtlich
        /// Zeilen und keine fertigen Einträge: Ein Aufrufer kann ihm keine Identität und keine bereits verschmolzene
        /// Karte geben, die er dann stillschweigend kürzen würde. Das Ergebnis ist das der Basisleser (eine Karte je Anker).
        public static func unbundled(
            rows: [Row], channels: [CachedChannelSnapshot], series: [CachedSeriesSnapshot]
        ) -> Reading {
            Reading(
                entries: fold(rows: rows) { _ in nil },
                channels: channels, series: series, generation: nil, hiddenMark: nil
            )
        }
    }

    /// Der Schlüssel einer Fassung für die Entdopplung (`FavoriteAnchor` selbst ist nicht `Hashable`).
    private struct AnchorKey: Hashable {
        let streamID: String?
        let seriesKey: String?
        let groupTitle: String?

        init(_ anchor: FavoriteAnchor) {
            switch anchor {
            case .stream(let id): (streamID, seriesKey, groupTitle) = (id, nil, nil)
            case .series(let key, let group): (streamID, seriesKey, groupTitle) = (nil, key, group)
            }
        }
    }

    /// Die Faltung. `rows` kommen in der Reihenfolge der Basisleser („zuletzt favorisiert zuerst“); `identity` gibt je Zeile
    /// die Identität oder `nil`.
    ///
    /// - Zeilen mit gleicher Identität bilden einen Eintrag; Vertreter und Datum sind die der Zeile mit dem frühesten
    ///   `addedAt` (bei gleichem Datum die erste der Eingabe).
    /// - Zeilen ohne Identität bilden je Anker einen Eintrag (Dubletten einmal, das neueste `addedAt` zählt wie in den
    ///   Basislesern).
    /// - Das Ergebnis ist nach dem Datum absteigend geordnet; bei Gleichstand gilt die Reihenfolge der Eingabe.
    public static func fold(rows: [Row], identity: (Row) -> TitleListIdentity?) -> [Entry] {
        fold(rows: rows, removed: [], identity: identity)
    }

    /// Die Faltung **mit entfernten Zeilen** (B-908 P6-7c-1a): Eine entfernte Zeile ist Mitglied des Titels ihrer Kennung, wenn
    /// ihre Form einen Ursprung hat. Datum und Position: das früheste `addedAt` **aller** Mitglieder; der Vertreter ist das früheste
    /// **gezeigte** Mitglied, bei „nur entfernt“ die Fassung aus `fallback` (dann ist `representativeIsMember` falsch und
    /// `memberIDs` beginnt nicht mit einer Vertreter-Zeile). Eine entfernte Zeile ist nie ein eigener Eintrag ohne Identität.
    /// Ohne entfernte Zeilen gleicht das Ergebnis dem der Faltung von P6-3a (Vertrag, `origins` kommen hinzu).
    public static func fold(rows: [Row], removed: [Removed], identity: (Row) -> TitleListIdentity?) -> [Entry] {
        var entries = foldShown(rows: rows, identity: identity)
        var positions = Array(entries.indices)
        var byIdentity: [TitleListIdentity: Int] = [:]
        for (index, entry) in entries.enumerated() { if let id = entry.identity { byIdentity[id] = index } }
        for (offset, gone) in removed.enumerated() {
            let slot = byIdentity[gone.identity]
            let origin: FavoriteAnchor? = slot.flatMap { entries[$0].origins[gone.form] } ?? gone.fallback
            guard let origin else { continue }
            if let slot {
                let entry = entries[slot]
                var origins = entry.origins
                origins[gone.form] = origin
                entries[slot] = Entry(
                    representative: entry.representative, identity: entry.identity, memberIDs: entry.memberIDs + [gone.row.id],
                    sortDate: min(entry.sortDate, gone.row.addedAt), origins: origins,
                    representativeIsMember: entry.representativeIsMember
                )
            } else {
                byIdentity[gone.identity] = entries.count
                positions.append(rows.count + offset)
                entries.append(Entry(
                    representative: origin, identity: gone.identity, memberIDs: [gone.row.id], sortDate: gone.row.addedAt,
                    origins: [gone.form: origin], representativeIsMember: false
                ))
            }
        }
        return zip(entries, positions).sorted { lhs, rhs in
            lhs.0.sortDate == rhs.0.sortDate ? lhs.1 < rhs.1 : lhs.0.sortDate > rhs.0.sortDate
        }.map(\.0)
    }

    /// Die Form einer Fassung: eine Stream-Kennung oder eine Verzeichnisidentität.
    static func form(of anchor: FavoriteAnchor) -> EntryForm {
        switch anchor {
        case .stream: .stream
        case .series: .directory
        }
    }

    private static func foldShown(rows: [Row], identity: (Row) -> TitleListIdentity?) -> [Entry] {
        var order: [(entry: Entry, index: Int)] = []
        var byIdentity: [TitleListIdentity: Int] = [:]
        var byAnchor: [AnchorKey: Int] = [:]
        var members: [[Row]] = []
        for (index, row) in rows.enumerated() {
            if let identity = identity(row) {
                if let slot = byIdentity[identity] {
                    members[slot].append(row)
                } else {
                    byIdentity[identity] = members.count
                    members.append([row])
                    order.append((Entry(representative: row.anchor, identity: identity, memberIDs: [], sortDate: row.addedAt), index))
                }
            } else if byAnchor[AnchorKey(row.anchor)] == nil {
                byAnchor[AnchorKey(row.anchor)] = members.count
                members.append([row])
                order.append((Entry(representative: row.anchor, identity: nil, memberIDs: [], sortDate: row.addedAt), index))
            }
        }
        let entries = zip(order, members).map { pair, group -> (entry: Entry, index: Int) in
            guard pair.entry.identity != nil else {
                return (Entry(
                    representative: group[0].anchor, identity: nil, memberIDs: [group[0].id], sortDate: group[0].addedAt,
                    origins: [form(of: group[0].anchor): group[0].anchor]
                ), pair.index)
            }
            // Der Vertreter ist das Mitglied mit dem frühesten Datum; bei gleichem Datum die erste Zeile der Eingabe.
            let earliest = group.enumerated().min { lhs, rhs in
                lhs.element.addedAt == rhs.element.addedAt ? lhs.offset < rhs.offset : lhs.element.addedAt < rhs.element.addedAt
            }?.element ?? group[0]
            // Der Ursprung je Form ist das früheste gezeigte Mitglied der Form (gleiche Regel wie der Vertreter).
            var origins: [EntryForm: FavoriteAnchor] = [:]
            for member in group.enumerated().sorted(by: { lhs, rhs in
                lhs.element.addedAt == rhs.element.addedAt ? lhs.offset < rhs.offset : lhs.element.addedAt < rhs.element.addedAt
            }) where origins[form(of: member.element.anchor)] == nil {
                origins[form(of: member.element.anchor)] = member.element.anchor
            }
            return (Entry(
                representative: earliest.anchor, identity: pair.entry.identity,
                memberIDs: [earliest.id] + group.filter { $0.id != earliest.id }.map(\.id), sortDate: earliest.addedAt,
                origins: origins
            ), pair.index)
        }
        return entries.sorted { lhs, rhs in
            lhs.entry.sortDate == rhs.entry.sortDate ? lhs.index < rhs.index : lhs.entry.sortDate > rhs.entry.sortDate
        }.map(\.entry)
    }
}
