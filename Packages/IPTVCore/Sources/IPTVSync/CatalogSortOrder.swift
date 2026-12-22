import Foundation

/// Sortierwahl der Filme-/Serien-Titel-Listen (B-439) — geräte-lokal je Kind gehalten
/// (`@AppStorage`). `recentlyAdded` sortiert absteigend, `oldestAdded` aufsteigend (B-578, Wunsch
/// des Users: beide Richtungen, wie schon bei A–Z/Z–A).
///
/// **Wonach, hängt am Quellentyp (B-640/B-659/B-708):** Xtream liefert ein echtes Einstelldatum
/// (`CachedChannel.providerAddedAt`, Xtream `added`); dort entscheidet das Datum und erst danach
/// die Anbieter-/Import-Reihenfolge. Eine M3U-Playlist liefert kein Datum — dort gilt die
/// Playlist-Position, und zwar mit der festen Annahme *neue Einträge stehen vorn*:
/// `recentlyAdded` beginnt beim ersten Eintrag, `oldestAdded` beim letzten.
///
/// Die `rawValue`s sind persistiert (`@AppStorage` je Kind), deshalb ist die Ergänzung bewusst
/// additiv: gespeicherte Altwerte bleiben gültig, `oldestAdded` kommt nur hinzu.
public enum CatalogSortOrder: String, Sendable, CaseIterable {
    case nameAsc, nameDesc, recentlyAdded, oldestAdded

    /// **Die Leserichtung einer Playlist ohne Einstelldatum** (B-708). `nil` bei alphabetischer
    /// Sortierung, weil die Playlist-Position dort nicht beteiligt ist.
    ///
    /// **Fest, und die Annahme dahinter wird hier offen benannt:** „Neueste zuerst" beginnt beim
    /// ERSTEN Eintrag der Datei. Beide Testquellen hängen neue **Filme** oben an, und das ist bei
    /// M3U-Playlisten die verbreitete Gewohnheit — eine Datei wächst am Kopf, weil das Anhängen
    /// unten den Nutzer zwänge, bis ans Ende zu blättern.
    ///
    /// **Für Serien gilt sie nicht mehr, und das ist gemessen** (B-726, 2026-08-17): Testanbieter B führt seine
    /// Serienlisten alphabetisch und hängt Neuzugänge UNTEN an, Testanbieter A oben — die Leserichtung ist
    /// also eine Eigenschaft von Anbieter UND Inhaltsart. Serien sortieren zuerst nach dem eigenen
    /// Datums-Stempel (`CachedSeries.firstSeenAt`); **dieser** Wert steuert bei ihnen nur noch den
    /// Positions-Tiebreak des ungestempelten Altbestands — und der wird in
    /// `seriesSortDescriptors` bewusst **umgedreht** (B-712 Gerätebefund 2026-09-09: Labels an
    /// Testanbieter B spiegelten die Wirklichkeit; Zuwachs am Serienblock-Ende). Filme/Kanäle bleiben hier
    /// unangetastet. Testanbieter A zahlt den Preis nur im ungestempelten Rest; gestempelte Serien beider
    /// Anbieter bleiben datumsrichtig.
    ///
    /// **Wer den nächsten Sortierbefund repariert, fängt also nicht hier an.** Für Filme ist die
    /// Annahme belegt richtig. An dieser Property drehen heißt Filme und Live mitdrehen.
    ///
    /// **Vorher stand hier das Gegenteil, und dazwischen lag ein Umweg.** Bis B-708 begann
    /// „Neueste zuerst" beim letzten Eintrag — bei beiden Testquellen falsch herum. Der erste
    /// Versuch, das zu heilen, ließ die App die Gewohnheit des Anbieters *beobachten*: Sie verglich
    /// bei jedem Aktualisieren Stichproben an beiden Enden und leitete daraus die Richtung ab. Der
    /// Mechanismus funktionierte, war aber für die Frage zu teuer — er kostete eine Messung je
    /// Aktualisierung, drei Schemafelder und einen Zustand, den niemand nachvollziehen konnte, wenn
    /// die Reihenfolge einmal überraschte. Eine fest benannte Annahme ist bei zwei möglichen
    /// Antworten die ehrlichere Lösung: Sie kann falsch sein, aber sie ist immer erklärbar.
    ///
    /// **Der Preis, ausdrücklich:** Bei einem Anbieter, der unten anhängt, sind beide Richtungen
    /// vertauscht. Es gibt kein Verhalten, das für alle stimmt — nur eines, das für die bekannten
    /// Quellen stimmt und für den Rest vorhersagbar bleibt.
    public var playlistPositionDirection: PlaylistPositionDirection? {
        switch self {
        case .nameAsc, .nameDesc: nil
        case .recentlyAdded: .firstEntryFirst
        case .oldestAdded: .lastEntryFirst
        }
    }

    /// Die Leserichtung für ein **Datum**. `nil` bei alphabetischer Sortierung.
    ///
    /// Zwei Bestände tragen ein Datum, und beide lesen es hier: das Einstelldatum des Anbieters bei
    /// Xtream (`CachedChannel.providerAddedAt`, B-640) und seit B-726 der eigene Datums-Stempel
    /// des Serien-Verzeichnisses (`CachedSeries.firstSeenAt`, Bedeutung dort). Ein Datum ist ein
    /// Datum — die Richtung ist für beide dieselbe.
    ///
    /// **Bewusst getrennt von `playlistPositionDirection`**, obwohl beide „neueste zuerst" heißen:
    /// Datum und Playlist-Position sind zwei verschiedene Größen, und ihre Richtungen fielen bis
    /// B-708 nur zufällig zusammen. Als ein gemeinsamer Wert wäre die Umkehr der Playlist-Regel
    /// stillschweigend auch bei Xtream angekommen — dort ständen dann die ältesten Filme oben.
    /// Diese Trennung bleibt; erweitert hat sich nur der Kreis der Datums-Leser.
    public var dateOrder: SortOrder? {
        switch self {
        case .nameAsc, .nameDesc: nil
        case .recentlyAdded: .reverse
        case .oldestAdded: .forward
        }
    }

    /// Reihenfolge der beiden Entdecken-Reihen auf der Startseite (B-646): links der neueste
    /// verfügbare Titel, nach rechts ältere.
    ///
    /// **Fest und bewusst nicht aus der Sortierwahl des Katalogs:** Die Reihen sind ein
    /// Schaufenster, keine durchblätterbare Liste. Ihre Reihenfolge gehört zur Startseite und soll
    /// sich nicht ändern, weil jemand im Filme-Tab anders sortiert hat. Es ist trotzdem exakt
    /// dieselbe Regel wie „Neueste zuerst" im Katalog — samt der M3U-Bedeutung oben.
    public static let discoverRail: CatalogSortOrder = .recentlyAdded
}

/// Globale Leserichtung der Playlist-Position, wenn kein Anbieterdatum existiert (B-659).
public enum PlaylistPositionDirection: Sendable, Equatable {
    case firstEntryFirst
    case lastEntryFirst

    var descriptorOrder: SortOrder {
        switch self {
        case .firstEntryFirst: .forward
        case .lastEntryFirst: .reverse
        }
    }

    /// Gegenrichtung — für den Serien-Tiebreak (B-712 Gerätebefund 2026-09-09).
    var flipped: PlaylistPositionDirection {
        switch self {
        case .firstEntryFirst: .lastEntryFirst
        case .lastEntryFirst: .firstEntryFirst
        }
    }
}
