import Foundation
import IPTVModels

/// **Die Identität einer M3U-Serie im Verzeichnis** (B-908 P4c-2, Plan §26.3): Quelle, Gruppe und `seriesKey`.
/// Dieselbe Serie in zwei Sprachgruppen sind zwei Verzeichnisidentitäten. Alle Felder sind `let`; ein leerer
/// Gruppentitel ist derselbe Eimer wie `nil` und wird schon im Initialisierer gefaltet (wie `ContentLockRules.folded`).
public struct SeriesDirectoryRef: Sendable, Equatable, Hashable {
    public let sourceID: UUID
    public let groupTitle: String?
    public let seriesKey: String

    public init(sourceID: UUID, groupTitle: String?, seriesKey: String) {
        self.sourceID = sourceID
        self.groupTitle = (groupTitle?.isEmpty ?? true) ? nil : groupTitle
        self.seriesKey = seriesKey
    }

    /// Die Verzeichnisidentität einer Zeile des Verzeichnisses; `nil` ohne Quelle.
    public init?(_ snapshot: CachedSeriesSnapshot) {
        guard let sourceID = snapshot.sourceID else { return nil }
        self.init(sourceID: sourceID, groupTitle: snapshot.groupTitle, seriesKey: snapshot.seriesKey)
    }

    /// Ob `snapshot` genau diese Verzeichnisidentität trägt.
    public func matches(_ snapshot: CachedSeriesSnapshot) -> Bool {
        SeriesDirectoryRef(snapshot) == self
    }
}

/// **Der Einstieg eines Titels** (B-908 P4a, Plan §22.4): der Titel, den der Nutzer geöffnet hat.
/// Der Film-Stream (P4a-2), die Xtream-Serie (P4c-1, Plan §26) und die M3U-Serie im Verzeichnis (P4c-2).
public enum TitleEntryRef: Sendable, Equatable, Hashable {
    case film(sourceID: UUID, streamID: String)
    /// Die Xtream-Serie: die Serien-Kennung der Katalogzeile (Art `.series`).
    case series(sourceID: UUID, streamID: String)
    /// Die M3U-Serie: eine Zeile des Serienverzeichnisses (keine Stream-Kennung).
    case directory(SeriesDirectoryRef)

    public var sourceID: UUID {
        switch self {
        case .film(let sourceID, _), .series(let sourceID, _): sourceID
        case .directory(let ref): ref.sourceID
        }
    }

    public var kind: ChannelKind {
        switch self {
        case .film: .vod
        case .series, .directory: .series
        }
    }

    /// Die Stream-Kennung der Katalogzeile; ein Verzeichniseinstieg hat keine (nicht `""`: leer ist eine Kennung).
    public var channelStreamID: String? {
        switch self {
        case .film(_, let streamID), .series(_, let streamID): streamID
        case .directory: nil
        }
    }

    /// Ob der Einstieg ein Film ist. Der Titelstand (P4b) gilt nur für Filme; Folgen haben ihn erst mit P5 (§26.2).
    public var isFilm: Bool {
        if case .film = self { return true }
        return false
    }
}

/// **Die frei wählbaren Fassungen eines Titels** (B-908 P4a): ausschließlich Fassungen, die das strenge
/// Eintrags-Urteil des Tors (`ContentLockResolver`) ebenfalls freigäbe — eine Fassung, deren Stream
/// auch in einer gesperrten Kategorie derselben Art steht, erscheint gar nicht (Nutzerentscheid N3).
///
/// Die Fassungen stammen aus **einer** Lese-Klammer: Zeilen, Generation und Urteil gehören zur selben
/// Lesung. Der Einstieg steht immer in der Liste (sonst liefert der Leser kein Deck).
public struct TitleVersionDeck: Sendable, Equatable {
    public let entry: TitleEntryRef
    public let scope: TitleVersionLookup.Scope
    /// Der Generationsmarker der Klammer, aus der die Fassungen stammen.
    public let generation: UUID?
    /// In Playlist-Reihenfolge, eine je Stream-Kennung, höchstens `TitleVersionLookup.versionCap`.
    public let versions: [CachedChannelSnapshot]

    public init(
        entry: TitleEntryRef, scope: TitleVersionLookup.Scope, generation: UUID?,
        versions: [CachedChannelSnapshot]
    ) {
        self.entry = entry
        self.scope = scope
        self.generation = generation
        self.versions = versions
    }
}

/// **Was der Deck-Leser über einen Einstieg sagt** (Plan §22.10 K3): Die zwei leeren Antworten sind
/// nicht dasselbe.
///
/// Alle Ausgänge von `ChannelCacheRepository.titleVersionDeck`:
/// - `.deck`: nur wenn Gate und Schalter offen sind, der Stempel vor und nach den Zeilen aktuell und
///   gleich war und der Einstieg selbst streng frei in der Liste steht.
/// - `.entryExcluded`: „alles gesperrt" oder mindestens eine Zeile des Einstiegs ist gesperrt — auch bei
///   veraltetem Stempel.
/// - `.ungrouped`: ein fehlendes Deck ohne positive Freigabe — Gate/Schalter zu, Stempel veraltet oder
///   zwischen den Lesungen gewechselt, keine Katalogzeile, Kennung leer oder uneindeutig, Einstieg nicht
///   in der Liste. Nie ein Freigabe-Urteil: Der Aufrufer verhält sich wie ohne Funktion.
/// - **Kein Rückgabewert:** Ein Generationswechsel verwirft den Versuch; erst ein stabiler Folgeversuch
///   liefert eines der obigen Ergebnisse (Wiederholung). Bleibt der Marker über alle Versuche unstet,
///   wirft der Leser `ChannelCacheError.inconsistentRead`. Ein Abfragefehler (auch der der Marker-Lesung)
///   wird unmittelbar weitergereicht, ohne Wiederholung. Wurf und fehlender Anker sind nie eine Freigabe.
public enum TitleVersionDeckResult: Sendable, Equatable {
    /// Keine Gruppierung (fehlendes Deck ohne positive Freigabe): Gate oder Nutzerschalter zu, Kennung nicht
    /// aktuell oder nicht eindeutig, keine Katalogzeile (etwa ein Download), Einstieg nicht in der Liste,
    /// Stempel wechselte zwischen den Lesungen. Ein Generationswechsel ist kein Grund, sondern Wiederholung
    /// oder Wurf (siehe oben).
    /// Wer das Deck liest, verhält sich wie ohne Funktion — der Einstieg bleibt das Ziel.
    case ungrouped
    /// Das **strenge** Urteil schließt den Einstieg aus (eine seiner Zeilen ist gesperrt, oder „alles
    /// gesperrt"). Ein Aufrufer gibt dann keine Aktion auf diesem Ziel frei; das Tor sperrt es ohnehin.
    case entryExcluded
    case deck(TitleVersionDeck)

    /// Das Deck, wenn es eines gibt.
    public var deck: TitleVersionDeck? {
        if case .deck(let deck) = self { return deck }
        return nil
    }
}
