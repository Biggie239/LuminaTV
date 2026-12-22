import CryptoKit
import Foundation
import IPTVModels
import IPTVProviders

/// Reine Mapping-Funktionen von Parser-/Provider-Typen auf `CachedChannelDTO`/`CachedProgrammeDTO`.
/// Kein I/O, keine Seiteneffekte — hier lebt die ADR-0002-Regel:
/// Xtream-Mappings setzen `streamURL` **immer** auf `nil`; M3U-URLs werden auf Credential-Signale
/// geprüft und im Zweifel **nicht** persistiert.
public enum ImportMapping {
    /// M3U-Direkt-URLs dürfen laut ADR 0002 nur dann in `streamURL` stehen, wenn sie **credential-frei**
    /// sind — viele Provider-Playlists tragen aber Zugangsdaten in der Kanal-URL (`user:pass@host`,
    /// `?token=…` oder Xtream-typische `/live/{user}/{pass}/{id}`-Pfade). Solche URLs werden erkannt
    /// und `streamURL` bleibt `nil` (Playback muss sie später zur Laufzeit auflösen).
    ///
    /// `streamID` ist für **alle** M3U-Einträge ein SHA256-Digest der Eintrags-URL: stabil über
    /// Refreshes hinweg (Wiedererkennung) und leakt nie Credential-Bestandteile in den Cache.
    ///
    /// **Anfrage-Header (B-893):** Trägt der Eintrag Header aus der Playlist (`hasRequestHints`),
    /// bleibt `streamURL` `nil` — die Adresse gehört dann zur Laufzeit-Auflösung, die Header und
    /// Adresse gemeinsam aus der Playlist holt. Ein gespeicherter Direktlink würde die Header
    /// umgehen und der Sender liefe ohne sie. `containerExtension`, `streamID` und
    /// `normalizedStreamKey` bleiben unverändert (alle aus der Adresse OHNE Anhang). Die Header
    /// selbst werden hier nie angefasst und nie gespeichert. Ein Parameter statt einer zweiten
    /// Funktion: Es gibt genau einen Produktionsweg.
    public static func m3uItem(_ item: ParsedM3UItem, hasRequestHints: Bool = false) -> CachedChannelDTO {
        let kind = classifyM3UKind(url: item.url, groupTitle: item.groupTitle, name: item.name)
        // B-425: Serien-Identität nur für `.series`-Einträge ableiten (Import-Zeit-Vorberechnung,
        // Muster B-410) — Live/VOD tragen keine Serien-Felder; Xtream läuft nicht über m3uItem.
        let grouping = kind == .series ? SeriesGrouping.derive(name: item.name) : nil
        return CachedChannelDTO(
            streamID: stableDigest(item.url),
            name: item.name,
            logoURL: item.tvgLogo,
            groupTitle: normalizedGroupTitle(item.groupTitle),
            tvgID: item.tvgID,
            streamURL: hasRequestHints || isCredentialBearing(item.url) ? nil : item.url,
            kind: kind,
            // B-583: Ein Endungs-Kürzel wird IMMER mitgeschrieben — auch wenn die Adresse selbst
            // wegen Zugangsdaten verworfen wird (ADR 0002 schützt Geheimnisse; ein bekanntes
            // Container-Kürzel ist keines). Ohne es hätten Auflösung und Downloads bei einer
            // Provider-Playlist NIE eine Endung: Dort trägt praktisch jede Zeile Zugangsdaten,
            // `streamURL` ist dann durchgehend `nil` und M3U kennt sonst keine Endung. (Die
            // frühere Wiedergabeweg-Anzeige auf den Detailseiten ist mit B-926 entfallen.)
            containerExtension: routingExtension(of: item.url),
            normalizedStreamKey: normalizedKey(item.url),
            seriesKey: grouping?.seriesKey,
            seriesDisplayTitle: grouping?.displayTitle,
            seasonNumber: grouping?.seasonNumber,
            episodeNumber: grouping?.episodeNumber,
            // B-707: `tvg-name` wurde bis hierher verworfen. Playlisten schmücken ihren
            // Anzeigenamen („UK: BBC One HD"), während dieses Feld den nackten Sendernamen trägt
            // („BBC One") — und genau der steht im XMLTV-Feed. Ohne ihn läuft der Namens-Rückfall
            // bei solchen Sendern ins Leere, obwohl die Zuordnung eindeutig möglich wäre.
            epgName: item.tvgName,
            // B-893 PR 2: `tvg-shift` (Zeile oder Kopf-Vorgabe, vom Parser schon aufgelöst).
            epgShiftSeconds: item.epgShiftSeconds,
            // B-893 PR 3: `tvg-chno` — nur Live sortiert danach; Filme und Serien tragen keine.
            channelNumber: kind == .live ? item.channelNumber : nil,
            // B-893 Teil 3: `radio="true"` — nur für Live-Sender; ein Film trägt nie das Abzeichen.
            isRadio: kind == .live && item.isRadio,
            // B-809: Beschreibung aus Playlist — Detailseiten ohne TMDB-Treffer bleiben sonst leer.
            plot: item.plot
        )
    }

    /// Kanonisches Endungs-Kürzel des Streams (B-583). `nil` heißt ausdrücklich
    /// „unbekannt" — geraten wird nicht.
    ///
    /// Der Wert wird NICHT roh aus dem Pfad übernommen, sondern über `StreamType.classify(url:)`
    /// aus der GANZEN Adresse abgeleitet und auf ein kanonisches Kürzel abgebildet:
    /// `…/hls/stream.ts` routet die Wiedergabe wegen des `/hls/`-Segments zu
    /// AVKit; die nackte Endung „ts" hätte VLC behauptet. Gespeichertes Kürzel und Wiedergabe
    /// benutzen dieselbe Einordnung und können nicht auseinanderlaufen.
    ///
    /// Zwei Sicherungen begrenzen, was überhaupt in die Datenbank darf:
    /// 1. Nur `http`/`https`. Bei rtsp/rtmp entscheidet das Protokoll über den Weg, nicht die
    ///    Endung — `rtsp://…/camera.mp4` würde sonst AVKit behaupten, während VLC spielt.
    /// 2. Nur Kürzel aus `MediaContainerExtension.known` (die
    ///    Liste ist seit einem gleichlautenden Fund auf PR #272 die gemeinsame Quelle für Import
    ///    und Download). Der Teil hinter
    ///    dem letzten Punkt ist bei Provider-Adressen keineswegs immer eine Endung:
    ///    `…/session.<access-token>` hätte den Token als „Endung" gespeichert und damit den
    ///    Credential-Schutz aus ADR 0002 an genau der Stelle unterlaufen, die ihn sichern soll.
    static func routingExtension(of urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        switch StreamType.classify(url: url) {
        case .hls: return "m3u8"
        case .dash: return "mpd"
        case .ts: return "ts"
        case .nativeFile, .unknown:
            // Kein Signal im übrigen Pfad — hier trägt allein die Endung die Information.
            let ext = url.pathExtension.lowercased()
            return MediaContainerExtension.known(ext)
        case .rtsp, .rtmp, .srt:
            // Bei http/https unerreichbar; explizit statt `default`, damit ein neuer Fall auffällt.
            return nil
        }
    }

    /// Normalisiert einen Gruppentitel: Whitespace getrimmt, leer → `nil`.
    /// M3U-Playlists liefern teils ein leeres `group-title`-Attribut (`group-title=""`), der
    /// Parser reicht das als leerer statt fehlender String durch — ohne Normalisierung entstünden
    /// zwei getrennte Buckets: „Ohne Gruppe" (`nil`) UND eine Gruppe mit leerem Anzeigenamen.
    /// `classifyM3UKind` bekommt bewusst weiter den ROHEN `item.groupTitle` (nicht diesen
    /// normalisierten Wert) — `matchesGroupPrefix` trimmt bereits selbst, ein zusätzlicher Trim
    /// hier wäre redundant, würde aber die beiden Aufrufstellen unnötig koppeln.
    static func normalizedGroupTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// **B-415** — konservative Kind-Heuristik für M3U-Einträge: viele reale Playlists (siehe
    /// Gerätetest-Fund B-410, 138k Einträge) markieren JEDEN Eintrag mit `#EXTINF` als generischen
    /// Stream, ohne verlässliches `type`-Attribut — der ungedeckelte LiveTV-Tab riss dadurch die
    /// gesamte VOD-/Serien-Bibliothek mit in eine einzige Liste. Default bleibt deshalb **`.live`**;
    /// `.vod`/`.series` nur bei eindeutigen Signalen — ein False Negative (VOD landet fälschlich
    /// unter Live) ist tolerierbar, ein False Positive (echter Live-Sender verschwindet aus Live)
    /// nicht.
    ///
    /// Prüfreihenfolge (dokumentiert, weil eine einzelne URL mehrere Signale gleichzeitig tragen
    /// kann): **Serien-Signale zuerst**, dann VOD-Signale, sonst `.live`. Grund: Xtream-Serien-
    /// Episoden liegen typischerweise unter einem `/series/…`-Pfad UND enden auf eine Video-Datei-
    /// Endung (z.B. `.mkv`) — ohne Serien-Vorrang würde die Datei-Endungs-Heuristik jede Episode
    /// fälschlich als VOD einstufen.
    ///
    /// Reine Stringlogik — keine Netzwerk-/Locale-Abhängigkeit. Nicht parsebare URLs liefern kein
    /// URL-Signal (kein Crash, kein automatisches „live" durch die URL allein) — der Gesamt-Default
    /// bleibt trotzdem `.live`, da dann kein anderes Signal übrig ist.
    static func classifyM3UKind(url: String, groupTitle: String?, name: String?) -> ChannelKind {
        // 1) Serien-Signale: URL-Pfadsegment „series", SxxExx-Muster im Namen, Gruppen-Präfix.
        if urlPathContainsSegment(url, matching: seriesPathSegments) { return .series }
        if let name, containsEpisodeMarker(name) { return .series }
        if matchesGroupPrefix(groupTitle, prefixes: seriesGroupPrefixes) { return .series }

        // 2) VOD-Signale: URL-Pfadsegment „movie"/„movies", Datei-Endung, Gruppen-Präfix.
        if urlPathContainsSegment(url, matching: vodPathSegments) { return .vod }
        if urlPathHasVODExtension(url) { return .vod }
        if matchesGroupPrefix(groupTitle, prefixes: vodGroupPrefixes) { return .vod }

        // 3) Default — konservativ live.
        return .live
    }

    private static let seriesPathSegments: Set<String> = ["series"]
    private static let vodPathSegments: Set<String> = ["movie", "movies"]
    private static let vodFileExtensions: Set<String> = ["mp4", "mkv", "avi", "m4v"]
    /// B-410 Teil 2: bare `"movie"` gestrichen — ein
    /// Gruppentitel wie „Movie News" (Entertainment-/Nachrichten-Bucket, kein VOD-Katalog) hätte
    /// sonst denselben False-Positive-Fehler wie das bloße `"serie"`-Präfix unten produziert. Die
    /// spezifischeren Formen `"movies"`/`"film"`/`"filme"` (VOD-Katalog-typische Beschriftung,
    /// keine bekannte Kollision mit Live-Gruppennamen) bleiben erhalten.
    private static let vodGroupPrefixes: Set<String> = ["vod", "movies", "film", "filme"]
    /// B-410 Teil 2: bare `"serie"` gestrichen — fing zuvor die
    /// Live-Fußball-Gruppe „Serie A" (italienische Liga) als vermeintliches Serien-Signal ab, weil
    /// `matchesGroupPrefix` nur das ERSTE Wort vergleicht. `"series"`/`"serien"` bleiben (deutlich
    /// spezifischere, keine bekannte Kollision mit Live-Gruppennamen).
    private static let seriesGroupPrefixes: Set<String> = ["series", "serien"]

    /// SxxExx-Muster (z.B. „S01E02", „S1E2", seit B-503 auch „S01 E01"/übliche Trenner),
    /// case-insensitiv, an beliebiger Stelle im Namen. Delegiert an `SeriesGrouping`, damit
    /// Klassifikation und Zerlegung garantiert dasselbe Muster verwenden.
    private static func containsEpisodeMarker(_ name: String) -> Bool {
        SeriesGrouping.containsEpisodeMarker(name)
    }

    /// Erstes alphanumerisches Wort des (getrimmten, kleingeschriebenen) Gruppentitels — deckt
    /// Trenner wie „VOD | Action" oder „Movies ➾ US" ab, ohne eine Trennzeichen-Liste zu pflegen
    /// (alles Nicht-Buchstaben/-Zahlen zählt als Trenner).
    private static func matchesGroupPrefix(_ groupTitle: String?, prefixes: Set<String>) -> Bool {
        guard let groupTitle else { return false }
        let trimmed = groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let firstWord = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first else {
            return false
        }
        return prefixes.contains(String(firstWord))
    }

    /// Nicht parsebare URLs liefern kein Pfad-Signal (konservativ — kein Crash, kein erfundenes Kind).
    private static func urlPathContainsSegment(_ raw: String, matching segments: Set<String>) -> Bool {
        guard let components = URLComponents(string: raw) else { return false }
        let pathSegments = components.percentEncodedPath.split(separator: "/").map { $0.lowercased() }
        return pathSegments.contains { segments.contains($0) }
    }

    private static func urlPathHasVODExtension(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw) else { return false }
        guard let last = components.percentEncodedPath.split(separator: "/").last else { return false }
        guard let dotIndex = last.lastIndex(of: ".") else { return false }
        let ext = last[last.index(after: dotIndex)...].lowercased()
        return vodFileExtensions.contains(String(ext))
    }

    /// Guard für credential-behaftete Stream-URLs (ADR 0002) — **Default-Deny statt Denylist**:
    /// (1) Userinfo (`user:pass@host`) → credential-behaftet.
    /// (2) **Jeder** Query-Parameter → credential-behaftet. Secrets verstecken sich hinter
    ///     beliebigen Namen (`token`, `wmsAuthSign`, `session`, `sid`, `ticket`, …) — eine
    ///     Namensliste bleibt zwangsläufig unvollständig. Die gecachte `streamURL` ist nur eine
    ///     Optimierung; ein False Positive kostet die Laufzeit-Auflösung, ein False Negative
    ///     leakt ein Secret in die DB. Deshalb: URLs mit Query grundsätzlich nicht persistieren.
    /// (3) Xtream-Pfad-Signatur (`…/live|movie|series/{user}/{pass}/{id}`) an beliebiger Position.
    /// Nicht parsebare URLs gelten konservativ als credential-behaftet.
    static func isCredentialBearing(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw) else { return true }
        if components.user != nil || components.password != nil { return true }
        if let items = components.queryItems, !items.isEmpty { return true }
        // Xtream-Signatur an beliebiger Pfad-Position: ein live|movie|series-Segment gefolgt von
        // GENAU drei Segmenten ({user}/{pass}/{id}) — fängt auch Panels hinter einem Präfix wie
        // `/panel/live/user/pass/42.ts`. WICHTIG: auf dem PERCENT-KODIERTEN Pfad zählen —
        // `components.path` dekodiert `%2F` zu `/` und würde bei Credentials mit kodiertem
        // Schrägstrich (z.B. `/live/de%2Fmo/pa%2Fss/42.ts`) die Segmentzahl verfälschen.
        let pathParts = components.percentEncodedPath.split(separator: "/").map { $0.lowercased() }
        if let marker = pathParts.firstIndex(where: { xtreamPathPrefixes.contains($0) }),
           pathParts.count - marker - 1 == 3 {
            return true
        }
        return false
    }

    private static let xtreamPathPrefixes: Set<String> = ["live", "movie", "series"]

    /// Zweistufige M3U-Kanal-Identität (beide Richtungen sind real):
    /// - `stableDigest` (EXAKT, volle URL): primärer Schlüssel — bewahrt Kanäle, die über die
    ///   Query selektiert werden (`play.php?channel=1` vs. `?channel=2`).
    /// - `normalizedKey` (Scheme+Host+Port+Pfad, ohne Query/Userinfo/Fragment): Heilungs-Fallback —
    ///   übersteht rotierende Tokens (teils pro Abruf), die den exakten Schlüssel zerstören.
    /// Der Resolver matcht erst exakt, dann normalisiert. Pathologischer Rest (Query-Selektion UND
    /// Token-Rotation gleichzeitig) bleibt ambig — dokumentierte Grenze.
    ///
    /// Intern (nicht `private`) für den Laufzeit-Resolver (`StreamURLResolver`, IPTVSync): beide
    /// Schlüssel müssen beim Playback exakt so neu gebildet werden können wie beim Import.
    static func stableDigest(_ raw: String) -> String {
        sha256Hex(raw)
    }

    /// Token-stabiler Zweitschlüssel — siehe `stableDigest`-Doc.
    static func normalizedKey(_ raw: String) -> String {
        sha256Hex(normalizedIdentity(raw))
    }

    private static let lowercaseHexDigits = Array("0123456789abcdef".utf8)

    private static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        var hex = [UInt8]()
        hex.reserveCapacity(64)
        for byte in digest {
            hex.append(lowercaseHexDigits[Int(byte >> 4)])
            hex.append(lowercaseHexDigits[Int(byte & 0x0f)])
        }
        guard let result = String(bytes: hex, encoding: .ascii) else {
            preconditionFailure("Die interne Hex-Tabelle muss ausschließlich ASCII enthalten")
        }
        return result
    }

    /// Token-stabile Identitäts-Form einer Stream-URL. Nicht parsebare URLs fallen auf den
    /// Roh-String zurück (deterministisch bleibt es trotzdem).
    private static func normalizedIdentity(_ raw: String) -> String {
        guard let components = URLComponents(string: raw) else { return raw }
        let scheme = components.scheme?.lowercased() ?? ""
        let host = components.host?.lowercased() ?? ""
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(components.percentEncodedPath)"
    }

    /// **ADR 0002:** `streamURL` bleibt `nil` — die Playback-URL enthält bei Xtream die Zugangsdaten
    /// im Klartext-Pfad und wird zur Laufzeit aus `streamID` + Keychain-Credentials rekonstruiert
    /// (`XtreamClient.streamURL(...)`), nie hier persistiert.
    ///
    /// `categoryNames` (category_id → Anzeigename, aus `liveCategories()`) liefert die Kanal-Gruppe —
    /// ohne sie landet jeder Xtream-Kanal unter „Ohne Gruppe" in der Kanal-Liste.
    public static func xtreamLive(
        _ stream: XtreamLiveStream,
        categoryNames: [String: String] = [:]
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: String(stream.streamID),
            name: stream.name ?? "",
            logoURL: nonEmpty(stream.streamIcon),
            groupTitle: stream.categoryID.flatMap { normalizedGroupTitle(categoryNames[$0]) },
            tvgID: nonEmpty(stream.epgChannelID),
            streamURL: nil,
            kind: .live,
            // B-893 Teil 3: exakter Abgleich auf die Panel-Angabe, keine Ähnlichkeit.
            isRadio: stream.streamType == "radio_streams",
            // B-891: Archiv nur bei `tv_archive == 1` UND positiver Dauer; alles andere heißt 0.
            archiveDays: stream.tvArchive == 1 ? max(0, stream.tvArchiveDuration ?? 0) : 0,
            isAdult: stream.isAdult == 1
        )
    }

    /// **ADR 0002:** analog zu `xtreamLive` — `streamURL` bleibt `nil`. `categoryNames` stammt
    /// hier aus `vodCategories()` (eigener Kategorien-Namespace, nicht der Live-Kategorien).
    public static func xtreamVOD(
        _ stream: XtreamVODStream,
        categoryNames: [String: String] = [:]
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: String(stream.streamID),
            name: stream.name ?? "",
            logoURL: nonEmpty(stream.streamIcon),
            groupTitle: stream.categoryID.flatMap { normalizedGroupTitle(categoryNames[$0]) },
            tvgID: nil,
            streamURL: nil,
            kind: .vod,
            containerExtension: nonEmpty(stream.containerExtension),
            providerAddedAt: providerAddedDate(from: stream.added),
            providerTMDBID: providerTMDBID(from: stream.tmdbID),
            providerRating: ProviderRating.normalized(stream.rating),
            isAdult: stream.isAdult == 1
        )
    }

    /// Panels senden `tmdb: 0` bzw. `"0"` für „nicht gesetzt" — dieselbe Regel wie in
    /// `EnrichmentIdentity`: nur positive Kennungen zählen.
    static func providerTMDBID(from raw: Int?) -> Int? {
        guard let raw, raw > 0 else { return nil }
        return raw
    }

    /// B-462: Xtream-`added` (Unix-Sekunden als String) → Datum. Null/negativ sind
    /// Panel-Platzhalter, keine ehrlichen Daten — `nil` (kein Badge statt „neu seit 1970").
    static func providerAddedDate(from raw: String?) -> Date? {
        guard let raw, let seconds = TimeInterval(raw), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// B-602: Xtream-`last_modified` der Serien-Übersicht → Datum.
    ///
    /// **Eigene Funktion statt Aufweichung von `providerAddedDate`:** Filme behalten ihre engere
    /// `added`-Semantik (nur Unix-Sekunden). Bei Serien liefern Panels denselben Wert dagegen
    /// uneinheitlich — mal Unix-Sekunden, mal ein Datum im Textformat. Wer nur Sekunden annähme,
    /// verwürfe still genau die Panels, für die die Serien-Markierung überhaupt beschlossen wurde.
    ///
    /// **Zeitzonen-Annahme UTC, und warum sie tragfähig ist:** Das Textformat nennt keine Zone.
    /// Der maximale Fehler einer falschen Annahme ist ein knapper halber Tag — und
    /// `HeroNewBadgeDecision` führt auf dem 14-Tage-Fenster bereits 24 Stunden Toleranz, genau
    /// für diese Fehlerklasse (abweichende Panel-Uhren). Ein Titel kann dadurch an der
    /// Fenstergrenze um Stunden früher oder später kippen, aber nie fälschlich als „neu" gelten.
    static func providerModifiedDate(from raw: String?) -> Date? {
        guard let raw else { return nil }
        if let seconds = TimeInterval(raw) {
            // Unix-Sekunden — dieselbe Platzhalter-Regel wie bei `added`.
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        return textualModifiedDateFormatter.date(from: raw)
    }

    /// Fester Formatierer (`en_US_POSIX`, UTC) — die Gebietsschema-freie Form ist Pflicht, sonst
    /// hinge das Einlesen eines Anbieter-Werts an den Geräteeinstellungen des Nutzers.
    private static let textualModifiedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// Serien als browsbare Einträge — bewusst OHNE `seriesInfo`-Abruf beim Import (kein N+1 pro
    /// Serie, keine Drosselung durchs Panel); Episoden lädt später die Detail-Ansicht separat.
    ///
    /// **ADR 0002:** `streamURL` bleibt `nil` — Serien-Playback wird über `seriesInfo`/Episoden
    /// gelöst (eigene Stream-IDs pro Episode), nicht über die Serien-ID selbst.
    ///
    /// **B-602 — die „NEU"-Markierung bedeutet bei Serien etwas anderes als bei Filmen, und das
    /// ist ein bewusster Produktentscheid (2026-07-31):** Die Serien-Übersicht liefert kein
    /// „eingestellt am", nur `last_modified`. Eine Serie gilt damit auch dann als neu, wenn das
    /// Panel bloß eine Folge nachgetragen hat — gelesen als „hier gibt es etwas Neues", nicht als
    /// „Erstlisting". Das ist das einzige ehrliche Neuheits-Signal, das die Schnittstelle für
    /// Serien hergibt; die saubere Alternative wäre gewesen, Serien dauerhaft ohne Markierung zu
    /// lassen. Bitte nicht als Fehler nachbessern.
    public static func xtreamSeries(
        _ series: XtreamSeries,
        categoryNames: [String: String] = [:]
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: String(series.seriesID),
            name: series.name ?? "",
            logoURL: nonEmpty(series.cover),
            groupTitle: series.categoryID.flatMap { normalizedGroupTitle(categoryNames[$0]) },
            tvgID: nil,
            streamURL: nil,
            kind: .series,
            containerExtension: nil,
            providerAddedAt: providerModifiedDate(from: series.lastModified),
            providerTMDBID: providerTMDBID(from: series.tmdbID),
            // B-835: dieselbe Regel wie bei Filmen (`xtreamVOD`).
            providerRating: ProviderRating.normalized(series.rating),
            isAdult: series.isAdult == 1
        )
    }

    /// `CachedProgramme.stop` ist non-optional; XMLTV markiert `stop` als `#IMPLIED` (offene
    /// Sendungen bei 24/7-/News-Sendern haben nur `start`). In dem Fall `stop = start` als
    /// dokumentierter Platzhalter — kein sinnvolles Enddatum bekannt.
    public static func programme(_ parsed: ParsedProgramme) -> CachedProgrammeDTO {
        CachedProgrammeDTO(
            channelTvgID: parsed.channelTvgID,
            title: parsed.title,
            desc: parsed.description,
            start: parsed.start,
            stop: parsed.stop ?? parsed.start
        )
    }

    /// Xtream-Panels liefern leere Strings statt `nil` für fehlende Icon-/EPG-Felder — als „nicht
    /// vorhanden" normalisieren, damit UI-Code nicht auf leere `AsyncImage`-URLs trifft.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
