import Foundation
import SwiftData

public enum ChannelKind: String, Codable, Sendable, CaseIterable {
    case live, vod, series

    /// Container-Endung, die Xtream-Stream-URLs bekommen, wenn das Panel selbst keine liefert
    /// (B-583).
    public var defaultContainerExtension: String {
        switch self {
        case .live: "ts"
        case .vod, .series: "mp4"
        }
    }
}

/// Lokaler Cache-Eintrag für einen Kanal/Titel (M3U/Xtream-Import).
/// NICHT über CloudKit synchronisiert — reiner Lesecache, jederzeit neu befüllbar.
@Model
public final class CachedChannel {
    // B-430: Ohne Index bedeutete jede Fenster-Abfrage der Gruppen-Navigation
    // (`channels(sourceID:kind:groupTitle:limit:offset:)`) einen vollen Tabellen-Scan über
    // bis zu 138k Zeilen PLUS Sortierung — pro Seite, bei jedem Gruppen-Tap und jedem
    // Nachladen. Der zusammengesetzte Index deckt Filter UND `name`-Sortierung der
    // Fenster-Abfrage ab; `streamID` separat für Punkt-Lookups (Weiterschauen-Join auf
    // Home, Favoriten-/Resolver-Abgleich). Lokales Cache-Modell (nie CloudKit) — die
    // Index-Migration ist unkritisch, schlimmstenfalls heilt ein Refresh den Cache neu.
    // B-425 ergänzt den seriesKey-Index: Episoden-Fenster der M3U-Serien-Detailseite
    // (Filter sourceID+kind+seriesKey, Sortierung season/episode nach dem Fetch — kleine Menge).
    // B-612 ergänzt `generation` in den beiden FENSTER-Indexen, und zwar direkt nach
    // `kindRawValue` — vor der ersten Sortierspalte. Die Position ist keine Geschmacksfrage:
    // `EPGImportDiagnostics` filtert nur (sourceID, kind) und sortiert nach
    // `[groupTitle, importOrder]`. Stünde `generation` HINTER `groupTitle`, läge sie zwischen zwei
    // Sortierspalten und bräche deren Index-Deckung — SQLite müsste je Seite die volle
    // Treffermenge sortieren. Davor ist sie schlicht ein weiterer Gleichheits-Filter.
    //
    // Bewusst NICHT in den Punkt-Lookup-Indexen (`[streamID]`, der B-472-Composite) und nicht im
    // seriesKey-Index: Dort grenzt der Index bereits auf eine Handvoll Zeilen ein, der
    // Rest-Filter kostet nichts — und jede zusätzliche Indexspalte verteuert den sechsstelligen
    // Insert des Imports.
    #Index<CachedChannel>(
        [\.sourceID, \.kindRawValue, \.generation, \.groupTitle, \.name],
        // B-724: dieselbe Spaltenfolge, nur auf den Sortiertitel. Der `name`-Index darüber bleibt
        // bestehen und trägt die Rückfall-Sortierung, solange der Stempel einer Quelle noch nicht
        // auf der aktuellen Fassung steht (`CachedSourceMeta.sortTitleVersion`). Beide Wege sind
        // damit JEDERZEIT gedeckt — ihn zu ersetzen statt zu ergänzen hätte die Rückfall-Sortierung
        // bis zur nächsten Aktualisierung der Quelle ungedeckt gelassen, auf den größten Gruppen
        // eines sechsstelligen Bestands. Das ist der Preis dieses siebten Index, bewusst gezahlt.
        [\.sourceID, \.kindRawValue, \.generation, \.groupTitle, \.sortTitle],
        [\.streamID],
        [\.sourceID, \.kindRawValue, \.seriesKey],
        // B-439/B-659: deckt „Neueste zuerst" ab letzter Playlist-Position DB-seitig,
        // analog zum `name`-Index oben. Das echte `importOrder`-Feld ist ohnehin die Schema-Hash-
        // Änderung, die die Lightweight-Migration (und damit den neuen Index) auf Bestands-Stores auslöst.
        [\.sourceID, \.kindRawValue, \.generation, \.groupTitle, \.importOrder],
        // B-640: deckt die datumsgestützte Fenster-Sortierung. Vier Gleichheitsspalten in
        // Prädikat-Reihenfolge, danach die beiden Sortierspalten in genau der Reihenfolge, in der
        // `channelSortDescriptors` sie anlegt. Beide Richtungen laufen als Vorwärts- bzw.
        // Rückwärtsscan über denselben Index, weil Primär- und Sekundärschlüssel dieselbe Richtung
        // tragen. Der Index oben bleibt bestehen: `ChannelFetch+Scans` (EPG-Diagnose) hängt
        // dokumentiert an genau dessen Spaltenfolge.
        [\.sourceID, \.kindRawValue, \.generation, \.groupTitle, \.providerAddedAt, \.importOrder],
        // B-472: deckt die Dreifach-Filter-Form (streamID+sourceID+kind) der Punkt- UND Batch-
        // Lookups (Home-Weiterschauen/-Favoriten/-Entdecken, Suche, Quellen-Favoriten). Ohne diesen
        // Composite wählt SQLites statistikloser Planner (Core Data legt kein ANALYZE/sqlite_stat1
        // an) einen der (sourceID, kind, …)-Indexe mit nur ZWEI Gleichheits-Spalten und scannt ALLE
        // Zeilen der (Quelle, Art) — gemessen ~91 ms/Lookup bei 138k; [\.streamID] allein wird für
        // diese Form ignoriert, weil er in der Kostenschätzung nur EINE Spalte matcht. Per SQLite-
        // Replay verifiziert (B-471/B-472).
        // B-934: Der Composite trägt nur, wenn die Generation NICHT als dritte Gleichheit im Prädikat
        // steht — beim `IN`-Lookup (`byStreamIDs`) wählt der Planer sonst den Generationsstreifen
        // (gemessen 22 ms bei 56.000 Zeilen). Dort filtert Swift die Generation nach.
        [\.sourceID, \.kindRawValue, \.streamID],
        // Schmaler Lösch-Index (B-612, Präzedenz `CachedProgramme`): Der Nachlauf des Umschwenks
        // und die Waisen-Räumung filtern ausschließlich über (Quelle, Generation). Ohne diesen
        // Eintrag liefen beide als Tabellen-Scan über den vollen Bestand.
        [\.sourceID, \.generation],
        // B-908 (Plan 4.1, K10): Fassungen eines Titels als Punktzugriff — Filter Quelle + Art +
        // Titel-Kennung, die Generation filtert die wenigen Treffer nach (wie beim
        // `streamID`-Composite oben). Der EINE neue Index des Kerns; die Warnung oben gilt
        // weiter, deshalb nur diese drei Spalten und kein Fenster-Index.
        [\.sourceID, \.kindRawValue, \.titleKey]
    )

    public var streamID: String = ""
    public var name: String = ""
    /// **Der sichtbare Titel als Sortierschlüssel** (B-724) — das Ergebnis von
    /// `TitleSanitizer.displayTitle` für Film und Serie, der Rohname für Live.
    ///
    /// Angezeigt wird der kurze Titel seit B-716, sortiert wurde aber weiter nach `name`: Eine
    /// Karte stand damit an der alphabetischen Position ihres **unsichtbaren** Präfixes
    /// (`DE|Breaking Bad` erschien unter D). Diese Spalte macht die sichtbare Ordnung sortierbar.
    ///
    /// **Live behält den Rohnamen**, weil Live auch in der Anzeige den Rohnamen behält (B-716):
    /// Ein Kürzel im Sendernamen gehört meist zum Sender. Für Live ist diese Spalte deshalb
    /// wertgleich mit `name`, und die Sortierung ändert sich dort nicht.
    ///
    /// Leer heißt: vor B-724 geschrieben. Dann greift der Stempel, und sortiert wird nach `name`.
    /// Additiv, Default `""`; lokales Cache-Modell (nie CloudKit).
    public var sortTitle: String = ""
    /// **Titel-Kennung** (B-908, Plan 3.1, `TitleIdentity`): Zeilen derselben (Quelle, Art) mit
    /// gleicher Kennung sind Fassungen desselben Titels. Leer heißt „wird nicht zusammengefasst"
    /// (Live, M3U-Folgenzeilen, Titel ohne Nummer und Jahr).
    ///
    /// **Eine abgeleitete Spalte mit Stempel:** Gültig ist sie erst, wenn
    /// `CachedSourceMeta.titleKeyVersion(for:)` für die Art auf `TitleIdentity.ruleVersion` steht;
    /// bis dahin gilt die Quelle als nicht zusammengefasst (Muster `sortTitle`). Der Vorgabewert
    /// `""` macht die Lightweight-Migration möglich — Bestandszeilen tragen ihn, bis der Import
    /// oder `TitleKeyReheal` sie füllt. Lokales Cache-Modell (nie CloudKit).
    public var titleKey: String = ""
    public var logoURL: String?
    public var groupTitle: String?
    public var tvgID: String?
    /// Direkte, **credential-freie** Stream-URL (z.B. manche M3U-Einträge). Für Xtream und
    /// tokenisierte Quellen **`nil` lassen** — die Playback-URL wird zur Laufzeit aus `streamID`
    /// + den Keychain-Credentials der Source rekonstruiert. NIE Zugangsdaten hier persistieren
    /// (siehe ADR 0002).
    public var streamURL: String?
    /// Gespeicherte Roh-Form von `kind` — **`#Predicate` kann keine Enums vergleichen** (siehe
    /// `SourceRepository.existingDuplicateID`), daher wird hier der `rawValue` persistiert und
    /// per Bulk-Delete-Predicate (`kindRawValue == …`) gefiltert. `kind` bleibt als computed
    /// Fassade nach außen unverändert. Lokales, jederzeit neu befüllbares Cache-Modell — eine
    /// Migration dieses Felds ist unkritisch (schlimmstenfalls einmalig ein leerer Cache).
    /// Bewusst KEINE Backfill-Migration alter `kind`-Werte: die App ist nie ausgeliefert worden
    /// (kein TestFlight), und der Zustand heilt sich beim ersten Refresh vollständig selbst —
    /// Alt-Zeilen defaulten auf "live", werden vom .live-scoped Replace entfernt und je Kind
    /// frisch eingefügt (keine Waisen, keine Duplikate nach einem vollen Refresh).
    public var kindRawValue: String = ChannelKind.live.rawValue
    /// Datei-Endung des Xtream-VOD-/Serien-Streams (z.B. "mp4") — für die spätere Playback-URL
    /// (`XtreamClient.streamURL(...)`). Bei Live-Kanälen und M3U-Einträgen `nil`.
    public var containerExtension: String?
    /// Token-stabiler Zweitschlüssel für M3U-Einträge (Digest der normalisierten URL, siehe
    /// `ImportMapping.normalizedKey`): Heilungs-Fallback des Laufzeit-Resolvers, wenn rotierende
    /// Tokens den exakten `streamID`-Match zerstören. Bei Xtream-Kanälen `nil`.
    public var normalizedStreamKey: String?
    public var sourceID: UUID?
    /// B-425: Serien-Identität für M3U-Episoden (normalisiert, siehe `SeriesGrouping`) — nur bei
    /// M3U-`.series`-Einträgen gesetzt; Xtream-Serien (bereits 1 Zeile = 1 Serie), Live und VOD
    /// bleiben `nil`. Dieser echte Schema-Ausbau ersetzt den früheren `indexMigrationAnchor`
    /// (B-430): `#Index` allein ändert SwiftDatas Schema-Fingerabdruck NICHT — die neuen Spalten
    /// hier sind die Hash-Änderung, die die Lightweight-Migration (und damit alle Indexe dieses
    /// Modells) auf Bestands-Stores auslöst.
    public var seriesKey: String?
    /// Staffel-/Folgen-Nummer aus dem SxxExx-Marker des Episoden-Namens (B-425) — `nil`, wenn
    /// kein Marker erkennbar (solche Episoden zeigt die Detailseite als flache „Folgen"-Liste).
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    /// B-462: Provider-Einstelldatum (Xtream `added`, Unix-Sekunden vom Panel) — ehrliches
    /// Neuheits-Signal fürs Hero-Badge. M3U liefert kein Datum und bleibt `nil` (kein Badge,
    /// Produktentscheid 2026-07-16). Additiv/optional: Lightweight-Migration, lokales Modell.
    public var providerAddedAt: Date?
    /// B-439/B-659: Anbieter-/Import-Reihenfolge (laufender Zähler beim Persistieren, 0-basiert in
    /// Playlist-/API-Reihenfolge). Ohne Anbieterdatum trägt sie „Neueste zuerst" vom letzten
    /// Playlist-Eintrag nach vorn; ein Refresh ersetzt den ganzen Cache. Additiv
    /// mit Default 0; Bestands-Zeilen sortieren bis zum nächsten Refresh stabil, aber bedeutungslos
    /// (alle 0). Lokales Cache-Modell (nie CloudKit) — Migration unkritisch (Muster B-425/B-430).
    public var importOrder: Int = 0
    /// Die Generation, zu der diese Zeile gehört (B-612). `nil` heißt „aus der Zeit vor dem
    /// Staging" und ist genau dann sichtbar, wenn die Quelle für diese Art noch nie umgeschaltet
    /// hat (`CachedSourceMeta.activeChannelGeneration(for:)` ist `nil`).
    ///
    /// **Was diese Spalte zusagt, ist SICHTBARKEIT, nicht Existenz** — dieselbe Regel wie bei
    /// `CachedProgramme.generation`: Bei gesetztem Marker ist ausschließlich die Marker-Generation
    /// sichtbar, alles andere ist Abfall. Es wäre falsch zu behaupten, es gäbe keine anderen
    /// Zeilen: Das Räumen des alten Bestands läuft absichtlich NACH dem Umschalten und darf
    /// scheitern, ohne den Import zu gefährden. Der Abfall verschwindet beim nächsten Import der
    /// Quelle oder beim Löschen der Quelle.
    ///
    /// **Diese Spalte ersetzt den bisherigen `lookupIndexAnchor` (B-472)** — er war ausdrücklich
    /// als Platzhalter angelegt, „beim nächsten ECHTEN Schema-Ausbau umzuwidmen", weil `#Index`
    /// allein SwiftDatas Schema-Fingerabdruck nicht ändert. Genau diesen Ausbau bringt B-612 mit,
    /// und damit löst dieses Feld die Lightweight-Migration inklusive der erweiterten Indexe aus.
    /// Lokales Cache-Modell (nie CloudKit) — Migration unkritisch, schlimmstenfalls heilt ein
    /// Refresh den Cache neu.
    public var generation: UUID?
    /// **Wann dieser Titel hier zum ersten Mal aufgetaucht ist** (B-708) — die Grundlage des
    /// „NEU"-Abzeichens bei M3U-Quellen.
    ///
    /// Eine M3U-Playlist trägt kein Einstelldatum; `providerAddedAt` bleibt dort ausnahmslos leer.
    /// Was die App stattdessen weiß, ist der eigene Beobachtungszeitpunkt: Beim Aktualisieren liegen
    /// alter und neuer Bestand kurz nebeneinander, und ein Titel, der vorher nicht da war, bekommt
    /// den Stempel von jetzt.
    ///
    /// **`nil` heißt „schon da gewesen", nicht „unbekannt".** Beim allerersten Import einer Quelle
    /// bleibt jede Zeile ungestempelt — es gibt keinen Vorgängerbestand, gegen den sich „neu"
    /// überhaupt bestimmen ließe, und alles zu stempeln hieße, dem Nutzer einen ganzen Katalog als
    /// Neuzugang zu verkaufen. Beobachtet wird ab dem zweiten Import.
    ///
    /// **Ein eigenes Feld und nicht `providerAddedAt`:** Jenes ist der erste Sortierschlüssel des
    /// B-640-Index. Es bei M3U zu füllen, würde die Sortierung dort von der Playlist-Position auf
    /// die Stempel-Reihenfolge umstellen — genau die Bedeutung, die B-708 gerade festgelegt hat.
    ///
    /// **Bewusst in KEINEM Index:** Nichts filtert oder sortiert danach; das Abzeichen liest aus
    /// Zeilen, die ohnehin geladen sind. Jede zusätzliche Indexspalte verteuert nur den
    /// sechsstelligen Insert des Imports. Dieser echte Schema-Ausbau ersetzt zugleich den früheren
    /// Platzhalter `sortIndexAnchor` (B-640) — er trug laut eigener Doku genau diesen Auftrag.
    /// Lokales Cache-Modell (nie CloudKit), Migration unkritisch.
    public var firstSeenAt: Date?

    /// **Der Name, unter dem der Programmführer diesen Sender kennt** (B-707) — das
    /// `tvg-name`-Feld einer M3U-Zeile, sofern der Anbieter es setzt.
    ///
    /// **Warum getrennt vom Anzeigenamen:** Playlisten schmücken ihren Anzeigenamen gern
    /// („UK: BBC One HD"), während `tvg-name` den nackten Sendernamen trägt („BBC One") — und
    /// genau der steht im XMLTV-Feed. Der Namens-Rückfall bliebe ohne dieses Feld für solche
    /// Sender wirkungslos, obwohl die Zuordnung eindeutig möglich wäre.
    ///
    /// **Keine Aufweichung der Regel:** Verglichen wird weiterhin buchstabengenau
    /// (Nutzerentscheid 2026-08-11). Dies ist ein ZWEITER exakter Schlüssel, keine Ähnlichkeit.
    /// Die Reihenfolge steht in `LiveProgrammeLayout.channelLookup`.
    ///
    /// `nil` bei Xtream (dort entscheidet die Kennung) und bei Playlisten ohne das Attribut.
    /// Lokales Cache-Modell, kein Index — nachgeschlagen wird nie danach, es reist nur mit.
    public var epgName: String?

    /// **EPG-Zeitversatz dieses Senders in Sekunden** (B-893 PR 2) — das `tvg-shift` der
    /// Playlist (Zeile oder `#EXTM3U`-Kopf), `nil` = kein Versatz. Angezeigte Zeit =
    /// XMLTV-Zeit + Versatz. Wie `epgName` ein lokales Cache-Modell ohne Index: Es reist nur mit,
    /// nachgeschlagen wird nie danach. Die Sendungen selbst bleiben unverschoben gespeichert;
    /// der Versatz gilt nur beim Lesen. Additiv, Default `nil` (Lightweight-Migration); Zeilen
    /// aus der Zeit vor dem Feld bekommen den Wert erst beim nächsten Import.
    public var epgShiftSeconds: Int?

    /// Wert von `channelSortNumber` für einen Sender **ohne** Nummer — größer als jede gültige
    /// Nummer (höchstens 999.999), damit solche Sender hinter allen nummerierten stehen.
    public static let noChannelNumber = Int(Int32.max)

    /// **Sendernummer des Anbieters als Sortierschlüssel** (B-893 PR 3, `tvg-chno`). Nicht
    /// optional, und das ist Absicht: SQLite sortiert `NULL` aufsteigend nach VORN — ein
    /// `Int?` stellte die Sender ohne Nummer vor die nummerierten, also genau verkehrt herum.
    /// „Keine Nummer" ist deshalb der größte Wert (`noChannelNumber`). Die Vorgabe steht am
    /// Schema (wie bei `importOrder`), damit die Lightweight-Migration Bestandszeilen damit
    /// füllt; sie sortieren dann wie vorher, weil die Sortierung ohnehin erst nach dem Stempel
    /// der Quelle (`CachedSourceMeta.liveHasChannelNumbers`) auf die Nummer schaut.
    /// Kein `#Index`: Die Sortierung läuft je Seite schon heute ohne Index (temporärer B-Baum).
    /// Additiv, lokales Cache-Modell (nie CloudKit).
    public var channelSortNumber: Int = CachedChannel.noChannelNumber

    /// Die Sendernummer, falls der Anbieter eine liefert.
    public var channelNumber: Int? {
        get { channelSortNumber == Self.noChannelNumber ? nil : channelSortNumber }
        set { channelSortNumber = newValue ?? Self.noChannelNumber }
    }

    /// **Radiosender** (B-893 Teil 3) — M3U `radio="true"` bzw. Xtream `stream_type == "radio_streams"`.
    /// Nur Live-Sender tragen es; speist ausschließlich das Radio-Abzeichen und die Player-Fläche
    /// ohne Bild. Kein Index (nie danach gefiltert). Additiv, Default `false` (Lightweight-
    /// Migration); Bestandszeilen bekommen den Wert beim nächsten Import. Lokales Cache-Modell.
    public var isRadio: Bool = false

    /// **Archivtiefe des Senders in Tagen** (B-891) — Xtream `tv_archive == 1` mit
    /// `tv_archive_duration > 0`; `0` = kein Archiv (M3U-Sender immer `0`). Speist nur das
    /// Angebot „laufende Sendung von vorn". Kein Index (nie danach gefiltert). Additiv, Default
    /// `0` (Lightweight-Migration); Bestandszeilen bekommen den Wert beim nächsten Import.
    /// Lokales Cache-Modell, nie CloudKit.
    public var archiveDays: Int = 0

    /// **Anbieterbeschreibung aus der M3U-Zeile** (B-809) — `#EXTDESC:` bzw.
    /// `tvg-description`/`plot`. Xtream lässt das Feld leer und liefert den Text über
    /// `vodInfo`/`get_series_info`. Additiv, Default `nil`; lokales Cache-Modell
    /// (nie CloudKit) — Migration unkritisch, schlimmstenfalls heilt ein Refresh den Cache.
    public var plot: String?

    /// **TMDB-Kennung, wie sie die Xtream-Übersicht (`get_vod_streams` / `get_series`) nennt.**
    ///
    /// Das Raster schlägt bisher nur über den Titel nach und findet deshalb viele Filme nicht,
    /// die die Detailseite über die Kennung sofort findet (Gerätebeobachtung 2026-10-09).
    /// Gelesen vom Karten-Nachschlag (`CardArtworkLoader`): Mit Kennung fragt das Raster TMDB
    /// direkt nach genau diesem Titel, statt nach dem Namen zu suchen. Am Gerät nachgezählt
    /// (2026-10-10, eine Xtream-Quelle): 41.633 von 55.779 Filmen und 12.260 von 12.321 Serien
    /// tragen eine. Fehlt sie oder kennt TMDB sie nicht, bleibt es bei der Titelsuche.
    ///
    /// `nil` bei M3U, bei Panels ohne das Feld und bei `0` (Panel-Platzhalter). Additiv,
    /// lokales Cache-Modell (nie CloudKit), kein Index.
    public var providerTMDBID: Int?

    /// **Wertung laut Anbieter** (B-822 PR 5a-2, B-783): kanonisch `"7.5"` — größer 0 bis 10,
    /// auf eine Nachkommastelle gerundet (Regel: `ProviderRating`). Das Kachel-Abzeichen liest sie ohne
    /// Netz aus der Zeile.
    ///
    /// Xtream-Serien tragen sie seit B-835 aus `get_series` (dort meist ganze Zahlen).
    /// `nil` bei M3U, Live-Sendern, Panels ohne das Feld und bei unbrauchbaren Werten (`0`, Text,
    /// über 10). Additiv, lokales Cache-Modell (nie CloudKit), kein Index.
    public var providerRating: String?

    /// **Das Datum, das über das „NEU"-Abzeichen entscheidet.**
    ///
    /// Die Regel liegt an EINER Stelle, weil sie an sieben Bildschirmen gebraucht wird. Das
    /// Anbieterdatum gewinnt, wo es existiert — es ist die Aussage des Anbieters selbst. Fehlt es
    /// (jede M3U-Quelle), zählt der eigene Beobachtungszeitpunkt.
    public var newBadgeDate: Date? { providerAddedAt ?? firstSeenAt }

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        streamID: String = "",
        name: String = "",
        sortTitle: String? = nil,
        logoURL: String? = nil,
        groupTitle: String? = nil,
        tvgID: String? = nil,
        streamURL: String? = nil,
        kind: ChannelKind = .live,
        sourceID: UUID? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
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
        importOrder: Int = 0,
        generation: UUID? = nil,
        titleKey: String = ""
    ) {
        self.titleKey = titleKey
        self.providerTMDBID = providerTMDBID
        self.providerRating = providerRating
        self.streamID = streamID
        self.name = name
        self.sortTitle = sortTitle ?? name
        self.logoURL = logoURL
        self.groupTitle = groupTitle
        self.tvgID = tvgID
        self.streamURL = streamURL
        self.kindRawValue = kind.rawValue
        self.sourceID = sourceID
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.seriesKey = seriesKey
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.providerAddedAt = providerAddedAt
        self.firstSeenAt = firstSeenAt
        self.epgName = epgName
        self.epgShiftSeconds = epgShiftSeconds
        self.channelSortNumber = channelNumber ?? Self.noChannelNumber
        self.isRadio = isRadio
        self.archiveDays = max(0, archiveDays)
        self.plot = plot
        self.importOrder = importOrder
        self.generation = generation
    }
}
