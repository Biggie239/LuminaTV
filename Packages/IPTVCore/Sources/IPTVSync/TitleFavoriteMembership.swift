import Foundation
import IPTVModels

/// **Die eine Regel, welche Favoritenzeilen zum Titel gehören** (B-908 P5b-2a, Plan §29.17.3 A9): rein, ohne
/// Speicher und ohne Uhr. **Anzeige** (der Stern der Detailseite) und **Mutation** (`setTitleFavorite`, Löschmenge
/// von `off`) rufen dieselbe Funktion — es gibt keinen zweiten Vergleich von Kennungen oder Ankern (ein
/// Quelltext-Test hält das fest).
///
/// Eine Zeile ist **Mitglied**, wenn alle Bedingungen zugleich gelten (Quelle, Art und Ankerform prüft die
/// Funktion selbst; die `@Query` der Seite liefert nur Kandidaten):
/// 1. Die Zeile gehört zur Quelle und zur Art des Decks.
/// 2. Sie hat die Ankerform eines Streams: eine nicht leere Stream-Kennung und **keinen** Serienschlüssel
///    (eine M3U-Verzeichniszeile ist kein Stream-Anker).
/// 3. Ihr Anker ist eine Fassung des **freien** Decks (das Deck enthält nur streng freie Fassungen).
/// 4. `TitleMembership.titleKey` ergibt über diesen Anker die Kennung des Decks: Die Kennung der Zeile ist leer
///    oder gleich. Eine **fremde** Kennung (Stream-Kennung wiederverwendet) macht die Zeile zu keinem Mitglied (K1).
///
/// **Kein Mitglied:** eine Zeile mit fremder Kennung auf einem Deck-Anker; eine Zeile mit passender Kennung auf einem
/// Anker außerhalb des Decks (entfernte, gesperrte oder ausgeblendete Fassung — D4, J4); eine Zeile einer anderen
/// Quelle oder Art.
///
/// **Duplikate** (CloudKit kann gleiche Zeilen erzeugen, kein `@Attribute(.unique)`): Alle Zeilen, die die Regel
/// erfüllen, sind Mitglieder, in der Reihenfolge der Eingabe. Die Löschmenge von `off` ist genau diese Liste.
///
/// **Drei Ankerformen** (B-908 P5b-3a, Plan §29.23.3 A, Korrektur D5): Film und Xtream-Serie tragen einen **Stream-Anker**
/// (Bedingungen oben, Art aus dem Deck). Die **M3U-Serie** trägt einen **Verzeichnis-Anker**; für sie gilt dieselbe Regel
/// mit anderer Ankerform:
/// 1. Quelle gleich, Art `.series`.
/// 2. Kanonische Verzeichnisform: `seriesKey` **nicht leer** und Stream-Kennung **leer**. Eine Mischzeile (beides gefüllt)
///    oder ein leerer `seriesKey` ist in **keinem** Deck Mitglied; eine Zeile ohne `seriesKey` ist ein Stream-Anker und im
///    Verzeichnis-Deck nie Mitglied, und umgekehrt.
/// 3. (`seriesKey`, gefaltete Gruppe) ist eine Fassung des freien Decks. Die Faltung (leere Gruppe wie `nil`) macht
///    `SeriesDirectoryRef` selbst.
/// 4. Die Kennung der Zeile ergibt die Deck-Kennung (leer oder gleich), wie bei Streams.
///
/// **Entfernte Fassung** (B-908 P6-7a, Plan §30.q.1): Ein Stern gilt für den Titel, nicht für eine Fassung. Eine Zeile auf einem
/// Anker **ohne Katalogzeile** (`TitleFavoriteGone`) ist ebenfalls Mitglied, aber nur mit **gesetzter** Kennung, die der des Decks
/// gleicht (`storedKeyClaimsGone`; eine leere gehört über keinen Anker zum Titel). Der Weg hat **keinen Sperr-Eingang**: Unter
/// greifender Sperre liefert der Leser (`TitleFavoriteGoneRead`) nie eine Menge. Vorhandene, aber gesperrte oder ausgeblendete
/// Fassungen sind nicht entfernt und bleiben Nicht-Mitglieder (D4, J4).
public enum TitleFavoriteMembership {
    /// Die Mitgliedszeilen unter `rows`, in Eingabereihenfolge. Leer heißt „kein Favorit“.
    public static func members(rows: [FavoriteChannel], deck: TitleVersionDeck) -> [FavoriteChannel] {
        members(rows: rows, deck: .stream(deck), gone: .none)
    }

    /// Anzeige: ob der Titel Favorit ist — dieselbe Regel, dieselbe Liste.
    public static func isFavorite(rows: [FavoriteChannel], deck: TitleVersionDeck) -> Bool {
        !members(rows: rows, deck: deck).isEmpty
    }

    /// Dieselbe Regel für das freie Deck in der Form seiner Seite.
    public static func members(rows: [FavoriteChannel], deck: TitleFavoriteDeck) -> [FavoriteChannel] {
        members(rows: rows, deck: deck, gone: .none)
    }

    public static func isFavorite(rows: [FavoriteChannel], deck: TitleFavoriteDeck) -> Bool {
        !members(rows: rows, deck: deck).isEmpty
    }

    /// **Mit entfernten Fassungen** (B-908 P6-7a): Mitglied ist eine Zeile auf einem Anker des Decks (Kennung leer oder gleich)
    /// oder, nur wenn `gone` zu genau diesem Deck gehört (`applies(to:)`), auf einem Anker ohne Katalogzeile (Kennung gesetzt
    /// und gleich). Mit `.none` bitgleich zu `members(rows:deck:)`.
    public static func members(rows: [FavoriteChannel], deck: TitleFavoriteDeck, gone: TitleFavoriteGone) -> [FavoriteChannel] {
        let present = deck.anchors
        let removed = gone.applies(to: deck) ? gone.anchors : []
        return rows.filter { row in
            guard let anchor = anchor(of: row, in: deck) else { return false }
            if present.contains(anchor) { return storedKeyAgrees(row.titleKey, titleKey: deck.titleKey) }
            return removed.contains(anchor) && storedKeyClaimsGone(row.titleKey, titleKey: deck.titleKey)
        }
    }

    public static func isFavorite(rows: [FavoriteChannel], deck: TitleFavoriteDeck, gone: TitleFavoriteGone) -> Bool {
        !members(rows: rows, deck: deck, gone: gone).isEmpty
    }

    /// **Der Anker einer Zeile in der kanonischen Form des Decks** (die einzige Stelle der Ankerform): Quelle und Art gleich,
    /// Stream-Form = nicht leere Kennung ohne Serienschlüssel, Verzeichnis-Form = Serienschlüssel nicht leer, Stream-Kennung
    /// leer (eine Mischzeile ist in keinem Deck eine Form). `nil` heißt: kein Anker dieses Decks. Ob er im Deck liegt oder
    /// entfernt ist, entscheidet der Aufrufer.
    static func anchor(of row: FavoriteChannel, in deck: TitleFavoriteDeck) -> TitleFavoriteAnchor? {
        switch deck {
        case .stream(let stream):
            guard row.sourceID == stream.scope.sourceID, row.kind == stream.scope.kind,
                  row.seriesKey == nil, !row.channelStreamID.isEmpty else { return nil }
            return .stream(row.channelStreamID)
        case .directory(let directory):
            guard row.sourceID == directory.entry.sourceID, row.kind == .series,
                  row.channelStreamID.isEmpty, let seriesKey = row.seriesKey, !seriesKey.isEmpty else { return nil }
            return .directory(SeriesDirectoryRef(sourceID: directory.entry.sourceID, groupTitle: row.seriesGroupTitle, seriesKey: seriesKey))
        }
    }

    /// **K1, an einer Stelle:** Die gespeicherte Kennung einer Favoritenzeile ist leer oder gleich der Kennung des Titels.
    /// Eine fremde Kennung (Stream-Kennung wiederverwendet) macht die Zeile zu keinem Mitglied. Auch der Leser der
    /// Favoriten-Liste (`favoriteTitleListing`) ruft diese Funktion für die Verzeichnis-Zeilen, statt selbst zu vergleichen.
    public static func storedKeyAgrees(_ storedKey: String?, titleKey: String) -> Bool {
        TitleMembership.titleKey(
            rowKey: storedKey, anchor: .present(key: titleKey, free: true), enforcing: false
        ) == titleKey
    }

    /// **K1 für entfernte Anker, an einer Stelle:** Die gespeicherte Kennung ist **gesetzt** und gleich der Kennung des Titels.
    /// Eine leere Kennung gehört über keinen entfernten Anker zum Titel (es gibt keinen Katalog, der sie bestätigte), eine
    /// fremde nie. Ruft dieselbe Zurechnungsregel wie `storedKeyAgrees` (Anker `.gone`, Kennung gesetzt, gleich).
    public static func storedKeyClaimsGone(_ storedKey: String?, titleKey: String) -> Bool {
        TitleMembership.titleKey(rowKey: storedKey, anchor: .gone, enforcing: false) == titleKey
    }
}

/// Der Anker einer Favoritenzeile in einer der beiden Formen (nur Regel und Leser des entfernten Ankers).
enum TitleFavoriteAnchor: Hashable {
    case stream(String)
    case directory(SeriesDirectoryRef)
}

/// **Das freie Deck eines Titels in der Form seiner Seite** (B-908 P5b-3a): Film und Xtream-Serie lesen ein
/// `TitleVersionDeck`, die M3U-Serie ein `SeriesDirectoryDeck`. Eine Hülle, damit Regel, Ticket und Stern **einen**
/// Typ kennen; die Regel (`TitleFavoriteMembership`) wählt die Ankerform.
public enum TitleFavoriteDeck: Sendable, Equatable {
    case stream(TitleVersionDeck)
    case directory(SeriesDirectoryDeck)

    public var sourceID: UUID {
        switch self {
        case .stream(let deck): deck.scope.sourceID
        case .directory(let deck): deck.entry.sourceID
        }
    }

    public var kind: ChannelKind {
        switch self {
        case .stream(let deck): deck.scope.kind
        case .directory: .series
        }
    }

    public var titleKey: String {
        switch self {
        case .stream(let deck): deck.scope.titleKey
        case .directory(let deck): deck.titleKey
        }
    }

    public var generation: UUID? {
        switch self {
        case .stream(let deck): deck.generation
        case .directory(let deck): deck.generation
        }
    }

    /// Die Anker der freien Fassungen dieses Decks.
    var anchors: Set<TitleFavoriteAnchor> {
        switch self {
        case .stream(let deck): Set(deck.versions.map { .stream($0.streamID) })
        case .directory(let deck): Set(deck.versions.compactMap { SeriesDirectoryRef($0).map(TitleFavoriteAnchor.directory) })
        }
    }

    /// Ob `origin` eine freie Fassung dieses Decks ist: gleiche Quelle, Art und Ankerform, und der Anker steht im Deck.
    public func contains(_ origin: TitleEntryRef) -> Bool {
        switch self {
        case .stream(let deck):
            guard origin.sourceID == deck.scope.sourceID, origin.kind == deck.scope.kind,
                  let streamID = origin.channelStreamID else { return false }
            return deck.versions.contains { $0.streamID == streamID }
        case .directory(let deck):
            guard case .directory(let ref) = origin, ref.sourceID == deck.entry.sourceID else { return false }
            return deck.versions.contains(where: ref.matches)
        }
    }
}
