import Foundation
import SwiftData
import IPTVModels

// T-010-artiger Struktur-Split (B-425): reine Verschiebung der Sendable-DTOs/-Snapshots aus
// `ChannelCacheRepository.swift` (file_length-Cap) — keine Verhaltensänderung, Typen unverändert.

/// Sendable-Schnappschuss eines Kanals für das Schreiben über die Aktor-Grenze — Mapper
/// (`ImportMapping`) bauen daraus; der Aktor selbst konstruiert das `@Model` intern.
public struct CachedChannelDTO: Sendable, Equatable {
    public let streamID: String
    public let name: String
    public let logoURL: String?
    public let groupTitle: String?
    public let tvgID: String?
    /// Siehe ADR 0002: für Xtream/tokenisierte
    /// Quellen **immer `nil`** — die Playback-URL wird zur Laufzeit aus `streamID` + Keychain rekonstruiert.
    public let streamURL: String?
    /// Token-stabiler Zweitschlüssel (M3U) — siehe `ImportMapping.normalizedKey`.
    public let normalizedStreamKey: String?
    public let kind: ChannelKind
    /// Datei-Endung des Xtream-VOD-/Serien-Streams (siehe `CachedChannel.containerExtension`).
    public let containerExtension: String?
    /// B-425: Serien-Identität/Staffel/Folge für M3U-`.series`-Einträge (siehe `SeriesGrouping`),
    /// sonst `nil`. `seriesDisplayTitle` wird NICHT am Kanal persistiert — es speist nur den
    /// Verzeichnis-Aufbau (`CachedSeries.displayTitle`) im Schreibpfad.
    public let seriesKey: String?
    public let seriesDisplayTitle: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    /// B-462: Provider-Einstelldatum (Xtream `added`) — ehrliches Neuheits-Signal fürs
    /// Hero-Badge; M3U liefert keins und bleibt `nil`.
    public let providerAddedAt: Date?
    /// B-707: `tvg-name` der Playlist-Zeile — der Name, unter dem der Programmführer den Sender
    /// kennt. Siehe `CachedChannel.epgName`.
    public let epgName: String?
    /// B-893 PR 2: EPG-Zeitversatz in Sekunden (`tvg-shift`) — siehe `CachedChannel.epgShiftSeconds`.
    public let epgShiftSeconds: Int?
    /// B-893 PR 3: Sendernummer des Anbieters (`tvg-chno`) — siehe `CachedChannel.channelSortNumber`.
    public let channelNumber: Int?
    /// B-893 Teil 3: Radiosender — siehe `CachedChannel.isRadio`.
    public let isRadio: Bool
    /// B-891: Archivtiefe in Tagen (0 = kein Archiv) — siehe `CachedChannel.archiveDays`.
    public let archiveDays: Int
    /// B-809: Anbieterbeschreibung aus `#EXTDESC:` / `tvg-description` / `plot`.
    public let plot: String?
    /// TMDB-Kennung laut Xtream-Übersicht — siehe `CachedChannel.providerTMDBID`.
    public let providerTMDBID: Int?
    /// Kanonische Anbieter-Wertung — siehe `CachedChannel.providerRating`.
    public let providerRating: String?
    /// Erwachsenen-Kennzeichen des Anbieters (Xtream `is_adult`). **Wird nicht am Kanal
    /// gespeichert** — es fließt beim Schreiben nur in `CachedChannelGroup.adultChannelCount`.
    public let isAdult: Bool
    /// **Titel-Kennung** (B-908, `TitleIdentity`) — wird vom Import (`ChannelCacheRepository
    /// .insertChannels`) über alle Zeilen einer (Quelle, Art) berechnet und hier mitgegeben; die
    /// Mapper lassen sie leer. Leer heißt „wird nicht zusammengefasst".
    public internal(set) var titleKey: String

    public init(
        streamID: String,
        name: String,
        logoURL: String? = nil,
        groupTitle: String? = nil,
        tvgID: String? = nil,
        streamURL: String? = nil,
        kind: ChannelKind,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        seriesKey: String? = nil,
        seriesDisplayTitle: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        providerAddedAt: Date? = nil,
        epgName: String? = nil,
        epgShiftSeconds: Int? = nil,
        channelNumber: Int? = nil,
        isRadio: Bool = false,
        archiveDays: Int = 0,
        plot: String? = nil,
        providerTMDBID: Int? = nil,
        providerRating: String? = nil,
        isAdult: Bool = false,
        titleKey: String = ""
    ) {
        self.titleKey = titleKey
        self.providerTMDBID = providerTMDBID
        self.providerRating = providerRating
        self.isAdult = isAdult
        self.streamID = streamID
        self.name = name
        self.logoURL = logoURL
        self.groupTitle = groupTitle
        self.tvgID = EPGChannelID.normalized(tvgID)
        self.streamURL = streamURL
        self.kind = kind
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.seriesKey = seriesKey
        self.seriesDisplayTitle = seriesDisplayTitle
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.providerAddedAt = providerAddedAt
        self.epgName = epgName
        self.epgShiftSeconds = epgShiftSeconds
        self.channelNumber = channelNumber
        self.isRadio = isRadio
        self.archiveDays = max(0, archiveDays)
        self.plot = plot
    }
}

/// Sendable-Schnappschuss einer EPG-Sendung für das Schreiben über die Aktor-Grenze.
public struct CachedProgrammeDTO: Sendable, Equatable {
    public let channelTvgID: String
    public let title: String
    public let desc: String?
    public let start: Date
    public let stop: Date

    public init(channelTvgID: String, title: String, desc: String? = nil, start: Date, stop: Date) {
        self.channelTvgID = EPGChannelID.normalized(channelTvgID) ?? ""
        self.title = title
        self.desc = desc
        self.start = start
        self.stop = stop
    }
}

/// Lesbarer Snapshot eines `CachedChannel`-Datensatzes — für Reads über die Aktor-Grenze (Tests/Aufrufer,
/// die keinen `@Query` nutzen können, z.B. außerhalb der UI).
///
/// `Identifiable` (B-410 Teil 2, Gruppen-Navigation): snapshot-basierte Listen (`ChannelGroupScreen`)
/// binden Auswahl/Präsentation direkt an den Snapshot (`fullScreenCover(item:)`, `ForEach`) — `id`
/// kombiniert Quelle/Art/Stream-ID wie bei `PlayableItem`, da `streamID` allein über Quellen/Kind-
/// Grenzen hinweg kollidieren könnte. `Hashable` (`CatalogGroupGridScreen`):
/// `.navigationDestination(item:)` (Serien-/Film-Push-Ziel bei Karten-Grids) verlangt `Hashable`,
/// nicht nur `Identifiable` — anders als `fullScreenCover(item:)`, das mit `Identifiable` auskommt.
public struct CachedChannelSnapshot: Sendable, Equatable, Hashable, Identifiable, Codable {
    public let streamID: String
    public let name: String
    /// **Der Wert, nach dem diese Seite tatsächlich sortiert wurde** (B-724).
    ///
    /// Nicht einfach `sortTitle` der Zeile: Ob die Sortierung dem Kurztitel oder noch dem
    /// Rohnamen folgt, entscheidet der Stempel der Quelle — und nur der Lesepfad kennt ihn.
    /// Wer aus einer sortierten Seite auf die Ordnung schließt, etwa die A–Z-Sprungleiste der
    /// Apple TV, muss denselben Wert lesen wie die Abfrage. Läse sie den Rohnamen, während die
    /// Abfrage nach dem Kurztitel ordnet, spränge sie an die falsche Stelle.
    ///
    /// Für alle anderen Zwecke ist der Wert bedeutungslos; angezeigt wird er nie.
    public let sortKey: String
    public let logoURL: String?
    public let groupTitle: String?
    public let tvgID: String?
    public let streamURL: String?
    public let kind: ChannelKind
    public let normalizedStreamKey: String?
    public let containerExtension: String?
    public let sourceID: UUID?
    /// B-425: Serien-Identität/Staffel/Folge (M3U-`.series`, siehe `SeriesGrouping`) — sonst `nil`.
    public let seriesKey: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    /// B-462: Provider-Einstelldatum (Xtream `added`) — siehe `CachedChannel.providerAddedAt`.
    public let providerAddedAt: Date?
    /// B-708: Eigener Erst-Sichtungs-Zeitpunkt für Quellen ohne Anbieterdatum — siehe
    /// `CachedChannel.firstSeenAt`.
    public let firstSeenAt: Date?
    /// B-707: Der Name, unter dem der Programmführer den Sender kennt — siehe
    /// `CachedChannel.epgName`.
    public let epgName: String?
    /// B-893 PR 2: EPG-Zeitversatz in Sekunden (`tvg-shift`) — siehe `CachedChannel.epgShiftSeconds`.
    public let epgShiftSeconds: Int?
    /// B-893 PR 3: Sendernummer des Anbieters (`tvg-chno`) — siehe `CachedChannel.channelSortNumber`.
    public let channelNumber: Int?
    /// B-893 Teil 3: Radiosender — siehe `CachedChannel.isRadio`. **Gespeichert als `Bool?`**
    /// (nur `true` oder `nil`), damit ein vor dem Feld gespeicherter Snapshot weiter dekodiert:
    /// Der synthetisierte Decoder verlangt für ein nicht optionales Feld den Schlüssel. `nil`
    /// statt `false` auch beim Schreiben, damit zwei gleiche Sender gleich verglichen werden.
    private let radioStorage: Bool?
    public var isRadio: Bool { radioStorage ?? false }
    /// B-891: Archivtiefe in Tagen — siehe `CachedChannel.archiveDays`. **Gespeichert als `Int?`**
    /// (nur Werte über 0 oder `nil`) nach demselben Muster wie `radioStorage`: Ein vor dem Feld
    /// gespeicherter Snapshot kennt den Schlüssel nicht und muss weiter dekodieren.
    private let archiveDaysStorage: Int?
    public var archiveDays: Int { archiveDaysStorage ?? 0 }
    /// B-809: Anbieterbeschreibung — siehe `CachedChannel.plot`.
    public let plot: String?
    /// TMDB-Kennung laut Xtream-Übersicht — siehe `CachedChannel.providerTMDBID`.
    public let providerTMDBID: Int?
    /// Kanonische Anbieter-Wertung — siehe `CachedChannel.providerRating`.
    public let providerRating: String?
    /// **Titel-Kennung** (B-908) — siehe `CachedChannel.titleKey`. **Gespeichert als `String?`**
    /// (nur nicht leere Werte, sonst `nil`) nach dem Muster von `radioStorage`: Ein vor dem Feld
    /// gespeicherter Snapshot kennt den Schlüssel nicht und muss weiter dekodieren. **Gilt nur,
    /// solange die Quelle für diese Art einen aktuellen Kennungs-Stempel trägt**
    /// (`ChannelFetch.hasCurrentTitleKeys`); Aufrufer, die gruppieren, fragen vorher danach.
    private let titleKeyStorage: String?
    public var titleKey: String { titleKeyStorage ?? "" }

    /// Das Datum, das über das „NEU"-Abzeichen entscheidet — dieselbe Regel wie am Modell, damit
    /// Bildschirme, die auf Schnappschüssen arbeiten, nicht ihre eigene bauen.
    public var newBadgeDate: Date? { providerAddedAt ?? firstSeenAt }

    /// **Alle Felder dieses Schnappschusses, die eine Adresse tragen.** Der Plakat-Kopf prüft sie
    /// vor dem Ablegen auf Zugangsdaten (`CatalogHeroPersistence`). Wer hier ein Adressfeld
    /// ergänzt, trägt es in diese Liste ein; ein Test hält jedes Feld mit „URL" im Namen dagegen.
    public var addressFields: [String?] { [logoURL, streamURL] }

    public var id: String { "\(sourceID?.uuidString ?? "-")/\(kind.rawValue)/\(streamID)" }

    /// Öffentlicher Memberwise-Init — der implizite ist nur `internal` und reicht nicht für
    /// Aufrufer außerhalb des Moduls (z.B. UI-Code, der einen `CachedChannel`-`@Query`-Treffer
    /// für `StreamURLResolver.resolvePlayURL(channel:source:)` in einen Snapshot umwandelt, ohne
    /// über den Aktor zu gehen — analog zu `SourceSnapshot`).
    public init(
        streamID: String,
        name: String,
        sortKey: String? = nil,
        logoURL: String? = nil,
        groupTitle: String? = nil,
        tvgID: String? = nil,
        streamURL: String? = nil,
        kind: ChannelKind,
        normalizedStreamKey: String? = nil,
        containerExtension: String? = nil,
        sourceID: UUID?,
        seriesKey: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        providerAddedAt: Date? = nil,
        firstSeenAt: Date? = nil,
        epgName: String? = nil,
        epgShiftSeconds: Int? = nil,
        channelNumber: Int? = nil,
        isRadio: Bool = false,
        archiveDays: Int = 0,
        plot: String? = nil,
        providerTMDBID: Int? = nil,
        providerRating: String? = nil,
        titleKey: String = ""
    ) {
        self.titleKeyStorage = titleKey.isEmpty ? nil : titleKey
        self.providerTMDBID = providerTMDBID
        self.providerRating = providerRating
        self.streamID = streamID
        self.name = name
        self.sortKey = sortKey ?? name
        self.logoURL = logoURL
        self.groupTitle = groupTitle
        self.tvgID = tvgID
        self.streamURL = streamURL
        self.kind = kind
        self.normalizedStreamKey = normalizedStreamKey
        self.containerExtension = containerExtension
        self.sourceID = sourceID
        self.seriesKey = seriesKey
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.providerAddedAt = providerAddedAt
        self.firstSeenAt = firstSeenAt
        self.epgName = epgName
        self.epgShiftSeconds = epgShiftSeconds
        self.channelNumber = channelNumber
        self.radioStorage = isRadio ? true : nil
        self.archiveDaysStorage = archiveDays > 0 ? archiveDays : nil
        self.plot = plot
    }

    /// Kopier-Konvenienz für UI-Code: `@Model`-Instanzen sind nicht `Sendable` (ADR 0002) — ein
    /// `CachedChannel`-`@Query`-Treffer muss vor dem Aktor-/Modul-Übertritt (Resolver,
    /// `PlayableItem`, …) auf diesen Sendable-Schnappschuss kopiert werden. Der Aufrufer bleibt
    /// für den Model-Kontext verantwortlich (Views lesen `channel` weiterhin auf dem MainActor,
    /// wie bisher) — dieser Init ersetzt nur die bisher pro View duplizierte Feld-für-Feld-Kopie
    /// (B-210).
    /// `sortKey` reicht der Lesepfad durch, wenn die Seite nach dem Kurztitel geordnet war.
    public init(copying channel: CachedChannel, sortKey: String? = nil) {
        self.init(
            streamID: channel.streamID,
            name: channel.name,
            sortKey: sortKey ?? channel.name,
            logoURL: channel.logoURL,
            groupTitle: channel.groupTitle,
            tvgID: channel.tvgID,
            streamURL: channel.streamURL,
            kind: channel.kind,
            normalizedStreamKey: channel.normalizedStreamKey,
            containerExtension: channel.containerExtension,
            sourceID: channel.sourceID,
            seriesKey: channel.seriesKey,
            seasonNumber: channel.seasonNumber,
            episodeNumber: channel.episodeNumber,
            providerAddedAt: channel.providerAddedAt,
            firstSeenAt: channel.firstSeenAt,
            epgName: channel.epgName,
            epgShiftSeconds: channel.epgShiftSeconds,
            channelNumber: channel.channelNumber,
            isRadio: channel.isRadio,
            archiveDays: channel.archiveDays,
            plot: channel.plot,
            providerTMDBID: channel.providerTMDBID,
            providerRating: channel.providerRating,
            titleKey: channel.titleKey
        )
    }
}

/// Lesbarer Snapshot eines `CachedProgramme`-Datensatzes — analog zu `CachedChannelSnapshot`.
public struct CachedProgrammeSnapshot: Sendable, Equatable {
    public let channelTvgID: String
    public let title: String
    public let desc: String?
    public let start: Date
    public let stop: Date
    public let sourceID: UUID?
}
