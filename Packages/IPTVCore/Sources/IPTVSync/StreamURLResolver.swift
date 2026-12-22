import Foundation
import IPTVModels
import IPTVParsing
import IPTVProviders

/// Löst zur Laufzeit die tatsächliche Wiedergabe-URL eines Kanals auf — die zweite Hälfte von
/// ADR 0002: `CachedChannel.streamURL` bleibt für Xtream/tokenisierte Quellen `nil`, die Playback-
/// URL wird erst hier, unmittelbar vor der Wiedergabe, aus Credentials (Keychain) bzw. einer
/// frisch geladenen Playlist rekonstruiert.
///
/// Aktor (statt `struct`), weil der M3U-Digest-Cache (siehe unten) über mehrere `resolvePlayURL`-
/// Aufrufe hinweg mutiert wird und dabei vor gleichzeitigem Zugriff geschützt sein muss.
///
/// **ADR 0002 — bewusst KEIN Logger in diesem Typ:** die aufgelöste URL (Xtream: Zugangsdaten im
/// Klartext-Pfad; M3U: ggf. Token in der Query) darf nie geloggt werden — auch nicht versehentlich
/// über eine String-Interpolation in einer Log-Zeile, die später erweitert wird.
/// Ergebnis einer Auflösung: die Wiedergabe-Adresse plus die Anfrage-Header, die die Playlist für
/// genau diesen Sender mitgibt (B-893). Beides lebt nur im Arbeitsspeicher — die Header werden
/// nirgends gespeichert und nie protokolliert.
public struct ResolvedStream: Sendable, Equatable {
    public let url: URL
    public let requestHints: StreamRequestHints?

    public init(url: URL, requestHints: StreamRequestHints? = nil) {
        self.url = url
        self.requestHints = requestHints
    }
}

public actor StreamURLResolver {
    private struct M3URefetchKey: Hashable {
        let sourceID: UUID
        let allowsCellular: Bool
    }

    let transport: HTTPTransport
    let store: any CredentialStoring

    /// Digest→URL-Zuordnungen je Quelle (`sourceID`) — ausschließlich im Aktor-Speicher (ADR 0002).
    /// Werden NIE nach SwiftData, UserDefaults oder sonst wohin geschrieben; verschwinden mit dem
    /// Prozess/der Resolver-Instanz. Zweistufig (siehe `ImportMapping.stableDigest`-Doc):
    /// exakter Schlüssel zuerst (bewahrt Query-selektierte Kanäle), normalisierter als
    /// Heilungs-Fallback bei rotierten Tokens.
    private var m3uExactCache: [UUID: [String: String]] = [:]
    private var m3uNormalizedCache: [UUID: [String: String]] = [:]
    /// Anfrage-Header je Quelle (B-893), Schlüssel = aufgelöste Adress-Zeichenkette (dieselbe, die
    /// in den beiden Maps oben als Wert steht). Nur Arbeitsspeicher wie die Maps; wird im selben
    /// bewachten Commit-Block gesetzt und zusammen mit ihnen geräumt.
    private var m3uRequestHints: [UUID: [String: StreamRequestHints]] = [:]

    /// Negativ-Gedächtnis je Quelle: Digests, die auch nach einem frischen Refetch fehlten.
    /// Verhindert, dass ein toter/entfernter Kanal bei JEDEM Tap erneut den kompletten
    /// Playlist-Download auslöst — erst ein erneuter Refetch (durch einen anderen Kanal)
    /// löscht das Gedächtnis und gibt dem Digest wieder genau eine Chance.
    private var m3uKnownMisses: [UUID: Set<String>] = [:]

    /// Epoch je Quelle: Aktoren sind an await-Punkten reentrant — ein Refetch, der VOR einem
    /// `invalidateCache` gestartet wurde, darf nach seiner Rückkehr die frisch geleerten Maps
    /// nicht mit altem Stand überschreiben. Jede Invalidierung erhöht die Epoch; ein Refetch
    /// committet sein Ergebnis nur, wenn die Epoch seit seinem Start unverändert ist.
    private var epochs: [UUID: Int] = [:]
    private var refetchGenerations: [UUID: Int] = [:]
    private var committedRefetchGenerations: [UUID: Int] = [:]

    /// In-Flight-Koaleszenz je Quelle **und Netzfreigabe**: Nur gleich freigegebene Resolves
    /// teilen einen Playlist-Download. Ein WLAN-only-Download darf dadurch nie an einen bereits
    /// über Mobilfunk begonnenen Playback-Refetch gekoppelt werden.
    private var inFlightRefetches: [M3URefetchKey: Task<Void, Error>] = [:]

    /// Quellen, für die der nächste Resolve die import-gecachte `streamURL` bewusst umgehen und
    /// frisch aus der Playlist auflösen soll — sonst wäre „Erneut versuchen" für Kanäle mit
    /// gecachter Direkt-URL ein stiller No-Op (die Maps konsultiert dieser Pfad nie).
    private var forceRefresh: Set<UUID> = []

    /// LRU-Stempel je M3U-Quelle (monotoner Zähler statt Date — deterministisch testbar).
    /// Die geteilte Resolver-Instanz lebt prozesslang (B-209): ohne Bound hielten gelöschte oder
    /// verwaiste Quellen (Löschung kann auch still via CloudKit-Sync von einem anderen Gerät
    /// kommen) ihre Playlist-Maps für immer. Übersteigt die Zahl getrackter Quellen
    /// `maxTrackedSources`, wird die am längsten unbenutzte komplett geräumt.
    private var lastUsed: [UUID: Int] = [:]
    private var usageCounter = 0
    private let maxTrackedSources = 8

    /// Obergrenze fürs Negativ-Gedächtnis je Quelle — es ist eine reine Optimierung (erspart
    /// Refetches für tote Kanäle) und darf oberhalb des Deckels verloren gehen.
    private let maxKnownMisses = 512

    /// Verwirft den kompletten Laufzeit-Zustand einer Quelle (Digest-Maps + Negativ-Gedächtnis)
    /// und markiert sie für einen erzwungenen Frisch-Abruf. Für „Erneut versuchen" in der UI:
    /// abgelaufene Token heilen nur über einen frischen Playlist-Abruf beim nächsten Resolve.
    public func invalidateCache(sourceID: UUID) {
        epochs[sourceID, default: 0] += 1
        m3uExactCache[sourceID] = nil
        m3uNormalizedCache[sourceID] = nil
        m3uRequestHints[sourceID] = nil
        m3uKnownMisses[sourceID] = nil
        forceRefresh.insert(sourceID)
    }

    /// Entfernt den kompletten Laufzeit-Zustand einer Quelle — für Quellen-Löschung und die
    /// LRU-Verdrängung (B-209). Die Epoch wird dabei ERHÖHT statt entfernt: ein noch laufender
    /// Refetch dieser Quelle darf nach der Eviction nicht mehr committen — entfernte man den
    /// Eintrag, fiele der Epoch-Guard auf den Default 0 zurück und ein Alt-Refetch mit
    /// Start-Epoch 0 käme fälschlich durch. Der zurückbleibende Int pro je gesehener Quelle
    /// ist bewusst in Kauf genommen (vernachlässigbar gegenüber den Playlist-Maps).
    public func evictSource(sourceID: UUID) {
        epochs[sourceID, default: 0] += 1
        m3uExactCache[sourceID] = nil
        m3uNormalizedCache[sourceID] = nil
        m3uRequestHints[sourceID] = nil
        m3uKnownMisses[sourceID] = nil
        forceRefresh.remove(sourceID)
        lastUsed[sourceID] = nil
    }

    /// LRU-Pflege: aktuelle Quelle stempeln und bei Überlauf die am längsten unbenutzte räumen —
    /// nie die aktuelle (wird gerade gebraucht) und nie eine mit laufendem Refetch: deren
    /// Epoch-Bump würde das In-Flight-Ergebnis verwerfen und der wartende Resolve endete
    /// fälschlich mit channelNotFound. Das Fenster ist dicht, weil der
    /// In-Flight-Eintrag synchron vor dem ersten await registriert wird; sind alle Kandidaten
    /// in-flight, ist der Bound vorübergehend überschritten und konvergiert beim nächsten Stempel.
    private func touchSource(_ sourceID: UUID) {
        usageCounter += 1
        lastUsed[sourceID] = usageCounter
        while lastUsed.count > maxTrackedSources {
            guard let oldest = lastUsed
                .filter({ $0.key != sourceID && !hasInFlightRefetch(for: $0.key) })
                .min(by: { $0.value < $1.value })?
                .key else { return }
            evictSource(sourceID: oldest)
        }
    }

    private func hasInFlightRefetch(for sourceID: UUID) -> Bool {
        inFlightRefetches.keys.contains { $0.sourceID == sourceID }
    }

    public init(transport: HTTPTransport, store: any CredentialStoring) {
        self.transport = transport
        self.store = store
    }

    public func resolvePlayURL(channel: CachedChannelSnapshot, source: SourceSnapshot) async throws -> URL {
        // Gecachte XTREAM-`.series`-Zeilen tragen die SERIEN-ID als streamID — der Episoden-Pfad
        // in `resolveXtream` würde daraus eine bogus `/series/…/{seriesID}.mp4`-URL bauen.
        // Spielbare Xtream-`.series`-Items entstehen ausschließlich aus `PlayableItem(episode:)`
        // (Detail-Ansicht); der Kanal-Weg behält für XTREAM das bisherige `unsupportedKind`.
        // Der Guard hängt bewusst am QUELLTYP, nicht am Kind allein
        // (B-410 Teil 2): bei M3U ist `.series` (seit der B-415-Kind-Heuristik) kein
        // Episoden-Container, sondern ein gewöhnlicher, direkt abspielbarer Playlist-Eintrag —
        // ohne diese Unterscheidung würde JEDES per Heuristik erkannte M3U-`.series`-Item beim
        // Abspielen `unsupportedKind` werfen, obwohl `ChannelRouting` es korrekt auf Direct-Play
        // routet (siehe `resolveM3U` unten, das denselben Fall identisch zu `.vod`/`.live` löst).
        guard channel.kind != .series || source.kind != .xtream else { throw ResolveError.unsupportedKind }
        return try await resolvePlayURL(item: PlayableItem(channelSnapshot: channel, title: channel.name), source: source)
    }

    /// Gemeinsamer Einstiegspunkt für Kanäle UND Episoden (`PlayableItem`). Kanal-Snapshots werden
    /// intern auf ein `PlayableItem` gemappt (siehe Überladung oben) — die eigentliche Auflösung
    /// kennt nur noch den Wert-Typ, nicht mehr die Herkunft (Cache vs. Episode).
    public func resolvePlayURL(item: PlayableItem, source: SourceSnapshot) async throws -> URL {
        try await resolvePlayURL(item: item, source: source, allowsCellular: true)
    }

    /// Download-Auflösungen geben ihre Netzfreigabe bis zum möglichen M3U-Refetch weiter.
    /// Der übliche Wiedergabeweg bleibt unverändert und darf Mobilfunk verwenden.
    public func resolvePlayURL(
        item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool
    ) async throws -> URL {
        try await resolveStream(item: item, source: source, allowsCellular: allowsCellular).url
    }

    /// Wie `resolvePlayURL`, liefert aber zusätzlich die Anfrage-Header der Playlist (B-893).
    /// Die URL-Varianten oben sind dünne Hüllen darum — es gibt genau einen Auflösungsweg.
    public func resolveStream(
        item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool
    ) async throws -> ResolvedStream {
        switch source.kind {
        case .xtream:
            return ResolvedStream(url: try resolveXtream(item: item, source: source))
        case .m3uURL:
            return try await resolveM3U(item: item, source: source, allowsCellular: allowsCellular)
        case .stalker:
            // Stalker-Quellen haben aktuell keinen definierten Playback-Pfad (Backlog).
            throw ResolveError.invalidSource
        }
    }

    // MARK: - Xtream

    private func resolveXtream(item: PlayableItem, source: SourceSnapshot) throws -> URL {
        let client: XtreamClient
        do {
            client = try ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
        } catch XtreamAccessError.missingCredential {
            throw ResolveError.missingCredential
        } catch let XtreamAccessError.credentialUnavailable(status) {
            // B-746: Muss VOR dem allgemeinen Zweig stehen — dort landete der gesperrte
            // Schlüsselbund bisher als `invalidSource` und damit ebenfalls im endgültigen Aus.
            throw ResolveError.credentialUnavailable(status)
        } catch {
            throw ResolveError.invalidSource
        }

        guard let streamID = Int(item.streamID) else { throw ResolveError.invalidSource }

        // Leere Extension wie fehlende behandeln — Panels liefern auch `container_extension: ""`,
        // und `?? "mp4"` allein griffe dann nicht: die URL endete auf `{id}.` statt auf einen
        // spielbaren Dateinamen. Hier am Engpass normalisiert (statt pro Aufrufer), damit jeder
        // Eingangsweg abgedeckt ist (Import normalisiert via `nonEmpty`).
        let itemExtension = item.containerExtension.flatMap { $0.isEmpty ? nil : $0 }

        let kind: XtreamStreamKind
        let ext: String
        switch item.kind {
        case .live:
            kind = .live
        case .vod:
            kind = .movie
        case .series:
            // Die Kennung ist hier die EPISODEN-ID (aus `seriesInfo`, siehe `PlayableItem(episode:)`)
            // — die Serien-Sammlung selbst hat keine spielbare Stream-ID.
            kind = .series
        }
        ext = itemExtension ?? item.kind.defaultContainerExtension

        do {
            return try client.streamURL(streamID: streamID, kind: kind, ext: ext)
        } catch {
            throw ResolveError.invalidSource
        }
    }

    // MARK: - M3U

    private func resolveM3U(
        item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool
    ) async throws -> ResolvedStream {
        // M3U kennt keine Episoden-Container — anders als bei Xtream ist ein per Heuristik als
        // `.series` erkannter Eintrag (B-415-Kind-Heuristik) trotzdem eine gewöhnliche, direkt
        // abspielbare Playlist-Zeile, keine über eine separate API auflösbare Staffel-/Episoden-
        // Struktur. `.series`/`.vod`/`.live` lösen deshalb identisch auf: gecachte `streamURL`
        // bzw. Digest→URL-Rekonstruktion über die neu geladene Playlist
        // (B-410 Teil 2 — vorher warf JEDES M3U-`.series`-Item hier `unsupportedKind`, obwohl
        // `ChannelRouting` es korrekt auf Direct-Play routet).
        try await resolveM3UPlayableChannel(
            item: item, source: source, allowsCellular: allowsCellular
        )
    }

    private func resolveM3UPlayableChannel(
        item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool
    ) async throws -> ResolvedStream {
        // Nur M3U-Resolves tracken — der Xtream-Pfad hält keinen Per-Quelle-Zustand (B-209).
        touchSource(source.id)

        // Fall 1: der Import hat schon eine credential-freie URL gecacht (ADR 0002) — direkt
        // nutzen, AUSSER die Quelle wurde per invalidateCache für einen Frisch-Abruf markiert
        // („Erneut versuchen": sonst wäre der Retry für diese Kanal-Klasse ein stiller No-Op).
        if !forceRefresh.contains(source.id), let cached = item.streamURL {
            guard let url = URL(string: cached) else { throw ResolveError.invalidSource }
            // Eine gecachte Adresse trägt nie Header (der Import legt Header-Sender ohne sie ab).
            return ResolvedStream(url: url)
        }

        // Fall 2: Digest→URL-Map je Quelle nachschlagen, bei Miss GENAU EIN (koaleszierter)
        // Refetch der Playlist — eine dauerhaft falsche/gelöschte streamID soll nicht bei
        // jedem Aufruf erneut die komplette Playlist nachladen.
        if let resolved = try cacheLookup(item: item, sourceID: source.id) {
            return resolved
        }

        // Bekannt-fehlender Digest (nach frischem Refetch nicht gefunden): sofort scheitern,
        // KEIN erneuter Playlist-Download pro Tap/Retry.
        if m3uKnownMisses[source.id]?.contains(item.streamID) == true {
            throw ResolveError.channelNotFound
        }

        // Epoch VOR dem Refetch festhalten: kommt währenddessen ein invalidateCache, darf dieser
        // Aufruf keinen Miss auf Basis des verworfenen Stands verriegeln.
        let epochAtStart = epochs[source.id, default: 0]

        try await refetchM3UDigestCache(source: source, allowsCellular: allowsCellular)

        if let resolved = try cacheLookup(item: item, sourceID: source.id) {
            // Frisch aufgelöst → Force-Refresh der Quelle ist erfüllt.
            forceRefresh.remove(source.id)
            return resolved
        }

        // Force-Refresh-Sonderfall: Kanal MIT gecachter streamURL, der in der frischen Playlist
        // nicht wiederfindbar ist (z.B. Alt-Zeile ohne normalizedStreamKey) — lieber die gecachte
        // URL zurückgeben als einen bisher spielbaren Kanal hart scheitern zu lassen.
        if forceRefresh.contains(source.id), let cached = item.streamURL, let url = URL(string: cached) {
            forceRefresh.remove(source.id)
            return ResolvedStream(url: url)
        }

        if epochs[source.id, default: 0] == epochAtStart {
            // Alt-Zeilen ohne normalizedStreamKey NICHT verriegeln: ihr Token-Rotations-Fallback
            // kann prinzipbedingt nie greifen — ein Latch schaltete sie dauerhaft tot, obwohl ein
            // Quellen-Refresh (schreibt die Keys neu) sie sofort heilt. Oberhalb des Deckels
            // wird nicht mehr gelatcht (B-209) — kostet nur den Refetch-Spar-Effekt.
            if item.normalizedStreamKey != nil, m3uKnownMisses[source.id, default: []].count < maxKnownMisses {
                m3uKnownMisses[source.id, default: []].insert(item.streamID)
            }
        }
        throw ResolveError.channelNotFound
    }

    /// Zweistufiger Map-Lookup: exakter Schlüssel (`streamID`) zuerst — bewahrt Query-selektierte
    /// Kanäle (`play.php?channel=1` vs. `?channel=2`); dann der normalisierte Zweitschlüssel als
    /// Heilungs-Fallback, wenn rotierende Tokens den exakten Match zerstört haben.
    /// Ein TREFFER mit unparsebarem URL-String ist ein Datenfehler (`invalidSource`), kein Miss —
    /// sonst würde ein existierender Kanal fälschlich als channelNotFound klassifiziert und
    /// nach einem verschwendeten Refetch ins Negativ-Gedächtnis verriegelt.
    private func cacheLookup(item: PlayableItem, sourceID: UUID) throws -> ResolvedStream? {
        if let hit = m3uExactCache[sourceID]?[item.streamID] {
            return try resolvedStream(address: hit, sourceID: sourceID)
        }
        if let key = item.normalizedStreamKey, let hit = m3uNormalizedCache[sourceID]?[key] {
            return try resolvedStream(address: hit, sourceID: sourceID)
        }
        return nil
    }

    /// Adresse + die zu genau dieser Adresse gehörenden Header (B-893).
    private func resolvedStream(address: String, sourceID: UUID) throws -> ResolvedStream {
        guard let url = URL(string: address) else { throw ResolveError.invalidSource }
        return ResolvedStream(url: url, requestHints: m3uRequestHints[sourceID]?[address])
    }

    /// Lädt die Playlist der Quelle neu und baut die Digest→URL-Map für `source.id` komplett neu
    /// auf (kein inkrementelles Merge — ein voller Refresh spiegelt am ehesten den aktuellen
    /// Provider-Stand wider). Der Digest ist derselbe `ImportMapping.stableDigest`, der auch beim
    /// Import in `streamID` gelandet ist — so bleibt der Kanal wiederfindbar.
    /// Koaleszierter, epoch-bewachter Refetch: parallele Resolves derselben Quelle teilen sich
    /// EINEN Download (In-Flight-Task); ein Ergebnis wird nur committet, wenn seit Task-Start
    /// kein `invalidateCache` lief (Epoch unverändert) — sonst würde ein veralteter Abruf die
    /// frisch geleerten Maps mit altem Stand überschreiben oder ein redundanter Zweit-Refetch
    /// das gerade befüllte Negativ-Gedächtnis blind zurücksetzen (Aktor-Reentranz an await-Punkten).
    private func refetchM3UDigestCache(
        source: SourceSnapshot, allowsCellular: Bool
    ) async throws {
        let key = M3URefetchKey(sourceID: source.id, allowsCellular: allowsCellular)
        if let inFlight = inFlightRefetches[key] {
            try await inFlight.value
            return
        }
        let epochAtStart = epochs[source.id, default: 0]
        let generation = refetchGenerations[source.id, default: 0] + 1
        refetchGenerations[source.id] = generation
        // Task {} innerhalb des Aktors erbt dessen Isolation — der Body (inkl. Commit) läuft
        // aktor-isoliert; der await-Punkt liegt nur im Transport-Download.
        let task = Task {
            try await self.performRefetch(
                source: source, epochAtStart: epochAtStart, generation: generation,
                allowsCellular: allowsCellular
            )
        }
        inFlightRefetches[key] = task
        defer { inFlightRefetches[key] = nil }
        try await task.value
    }

    private func performRefetch(
        source: SourceSnapshot, epochAtStart: Int, generation: Int, allowsCellular: Bool
    ) async throws {
        let playlistURL: URL
        do {
            playlistURL = try ProviderAccess.m3uPlaylistURL(source: source, store: store)
        } catch M3UAccessError.missingCredential {
            throw ResolveError.missingCredential
        } catch let M3UAccessError.credentialUnavailable(status) {
            // B-746, Begründung am Xtream-Zweig.
            throw ResolveError.credentialUnavailable(status)
        } catch {
            throw ResolveError.invalidSource
        }

        let data: Data
        do {
            data = try await transport.dataWithNetworkPolicy(playlistURL, allowsCellular)
        } catch {
            // Nur der sanitierte Code weiterreichen — der rohe URLError trägt die (ggf.
            // token-behaftete) Playlist-URL im userInfo.
            throw ResolveError.network((error as? URLError)?.code)
        }

        let playlist: ParsedM3UPlaylist
        do {
            playlist = try M3UParser().parsePlaylist(data)
        } catch {
            throw ResolveError.invalidSource
        }

        var exactMap: [String: String] = [:]
        var normalizedMap: [String: String] = [:]
        for item in playlist.items {
            exactMap[ImportMapping.stableDigest(item.url)] = item.url
            // Kollisionen im normalisierten Namespace (mehrere Einträge, gleicher Pfad, nur
            // Query verschieden): first-wins, deterministisch — der Fallback greift ohnehin nur,
            // wenn der exakte Match schon gescheitert ist.
            let key = ImportMapping.normalizedKey(item.url)
            if normalizedMap[key] == nil { normalizedMap[key] = item.url }
        }
        // Epoch-Guard: lief währenddessen ein invalidateCache, ist dieses Ergebnis verworfen —
        // die geleerten Maps bleiben leer, der NÄCHSTE Resolve holt frisch.
        guard epochs[source.id, default: 0] == epochAtStart,
              generation > committedRefetchGenerations[source.id, default: 0] else { return }
        m3uExactCache[source.id] = exactMap
        m3uNormalizedCache[source.id] = normalizedMap
        m3uRequestHints[source.id] = playlist.requestHints
        committedRefetchGenerations[source.id] = generation
        // Frische Playlist-Daten machen altes Negativ-Wissen ungültig — jeder Digest bekommt
        // gegen den neuen Stand wieder genau eine Chance. (Blind-Resets durch redundante
        // Zweit-Refetches verhindert die In-Flight-Koaleszenz.)
        m3uKnownMisses[source.id] = []
    }
}
