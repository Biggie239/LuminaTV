import Foundation
import IPTVModels
import IPTVParsing
import IPTVProviders
import os

/// Fehlerstufe, in der ein Import teilweise gescheitert ist — landet in
/// `ImportSummary.partialFailures`, wenn die betroffene Stufe unabhängig von den übrigen ist
/// (Live-Streams sind die einzige Pflichtstufe und werfen stattdessen, siehe `ImportError`).
/// `CaseIterable` seit B-788: Die Messzeile führt die Stufen in einer festen Reihenfolge auf,
/// und ein Test hält diese Liste gegen die Aufzählung. Ohne das fiele eine später ergänzte
/// Stufe still aus jeder Messung, ohne dass irgendetwas rot würde.
public enum ImportStage: Sendable, Equatable, Hashable, CaseIterable {
    case channels
    case vod
    case series
    case epg

    /// Die Stufe, in der eine Kanal-Art importiert wird.
    ///
    /// Live heißt in der Stufenzählung `channels` — historisch, weil die Stufe zuerst nur Live
    /// kannte. Die Zuordnung steht hier einmal, damit kein Aufrufer Art und Stufe getrennt
    /// mitführt und sie irgendwann falsch paart (B-788).
    public init(_ kind: ChannelKind) {
        switch kind {
        case .live: self = .channels
        case .vod: self = .vod
        case .series: self = .series
        }
    }

    /// Live, Filme und Serien legen den Katalog um. EPG ändert keine Detail-Stände.
    public var replacesCatalog: Bool {
        switch self {
        case .channels, .vod, .series: true
        case .epg: false
        }
    }
}

/// Typisierte Fehler des Import-Koordinators. Kein Klartext-Secret in einem dieser Fälle —
/// Nachrichten dürfen ins Log, die Fehlerwerte selbst enthalten nie Zugangsdaten.
public enum ImportError: Error, Sendable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// Das geladene Secret ergibt keine gültige URL (M3U) bzw. keinen gültigen Payload (Xtream).
    case invalidURL
    /// Transport-/Netzwerkfehler beim Laden von Playlist/API/EPG (offline, Server nicht erreichbar).
    /// Bewusst nur der sanitierte `URLError.Code` statt des rohen Fehlers: `URLError` trägt in
    /// seinem userInfo die fehlgeschlagene URL — bei Xtream inklusive `username`/`password` in der
    /// Query, bei M3U ggf. Token. Der rohe Fehler darf diesen Typ nie verlassen (ADR 0002).
    case network(URLError.Code?)
    /// Der Anbieter hat die Zugangsdaten abgelehnt (Xtream `authFailed`).
    case authentication
    /// Der Anbieter meldet den Zugang als abgelaufen (B-892, Xtream `accountExpired`). Der
    /// vorhandene Bestand bleibt unberührt — die Anmeldung scheitert vor jedem Schreiben.
    case accountExpired
    /// Der Server nimmt die Anmeldung nicht an (B-994, Xtream `loginNotAccepted`): Zugangsdaten
    /// oder Adresse stimmen nicht. Der vorhandene Bestand bleibt unberührt.
    case loginNotAccepted
    /// Parser-Fehler (M3U/XMLTV) oder Xtream-Decoding-Fehler.
    case parse(Error)
    /// Die Playlist kam vollständig an, ließ sich aber nicht auf dem Gerät ablegen (B-744).
    ///
    /// Praktisch immer ein voller Speicher. Ein eigener Fall, weil die Ursache **am Gerät** liegt:
    /// Als Netzfehler gemeldet beschuldigte die App den Anbieter für etwas, wogegen dieser nichts
    /// tun kann — und der Nutzer suchte an der falschen Stelle. Nur der Weg über die
    /// Hintergrund-Übertragung kann ihn erzeugen; der Speicher-Weg über `HTTPTransport` hält die
    /// Playlist gar nicht erst als Datei.
    case storageUnavailable
    /// Die Quelle existiert nicht mehr — sie wurde gelöscht, während dieser Import lief (B-616).
    ///
    /// **Kein Fehler im Sinne von „etwas ist schiefgegangen".** Der Nutzer hat die Quelle bewusst
    /// entfernt; dass die Aktualisierung dann endet, ist das erwartete Verhalten und wird ihm nicht
    /// als Problem gemeldet (Produktentscheid: „die Aktualisierung hört leise auf").
    case sourceRemoved
}

/// Fortschritts-Ereignis einer einzelnen Import-Stufe — für ein UI-Overlay, das dem Nutzer
/// zeigt, wo der Import gerade steht. Rein informativ: die eigentliche Erfolgs-/Fehler-Semantik
/// bleibt in `ImportSummary` (Rückgabewert) und `ImportError` (Wurf), nicht in den Events.
public enum ImportProgressEvent: Sendable, Equatable {
    case stageStarted(ImportStage)
    case stageCompleted(ImportStage, count: Int)
    /// Stufe lief best-effort und wurde übersprungen (z.B. EPG ohne `url-tvg`, VOD-Fetch-
    /// Teilfehler) — konsistent zu `ImportSummary.partialFailures` bzw. `epgSkipped`.
    case stageSkipped(ImportStage)
    /// Zwischenstand EINER noch laufenden Stufe (B-414) — feuert zusätzlich zu `stageStarted`/
    /// `stageCompleted`, nie statt eines der beiden. `count` ist der kumulierte, bereits
    /// geschriebene Bestand dieser Stufe; die Frequenz folgt `ChannelCacheRepository`s
    /// Batch-Größe (Standard 2000), ist also natürlich gedrosselt. Gedacht für die minutenlange
    /// EPG-Stufe großer Playlists, in der sonst zwischen Start und Ende nichts zu sehen war.
    case stageProgress(ImportStage, count: Int)
}

/// Callback für `ImportProgressEvent`s. `@Sendable`, da er aus dem Import-Task heraus synchron
/// aufgerufen wird — der Aufrufer verantwortet eigene Thread-Sicherheit beim Einsammeln.
public typealias ImportProgressHandler = @Sendable (ImportProgressEvent) -> Void

/// Ergebnis eines Imports — Kanal-/Sendungszahl, ob die EPG-Stufe übersprungen wurde, und in
/// welchen Stufen ein (nicht-fataler) Teilfehler aufgetreten ist. Mehrere Stufen können
/// unabhängig voneinander scheitern (z.B. VOD UND EPG in einem Lauf), deshalb ein Set statt
/// eines einzelnen optionalen Werts.
public struct ImportSummary: Sendable, Equatable {
    /// Warum die EPG-Stufe ohne Teilfehler übersprungen wurde.
    ///
    /// Beide Fälle liefen bisher unter einem gemeinsamen `epgSkipped` zusammen, und der alte
    /// Hinweistext („nicht gefunden") war für beide vage genug, um zu stimmen. Deshalb wird jetzt
    /// unterschieden, statt eine Aussage zu treffen, die die Daten nicht tragen: `noAddressInPlaylist`
    /// benennt den Ausweg (eigene Adresse), `unusableAddress` legt die Ursache beim Anbieter nahe.
    /// Der frühere Text sprach hier von **dauerhaft** nicht verfügbar, was nur im ersten Fall wahr
    /// war — seit B-733 PR 3 (Punkt 1) ist der Nutzertext neutral formuliert (siehe `epgSkipText`).
    public enum EPGSkipReason: Sendable, Equatable {
        /// Weder Kopfadresse noch Ableitung noch eigene Adresse.
        case noAddressInPlaylist
        /// Die Playlist nennt eine Adresse, sie ist aber unbrauchbar (relativ, ohne Host, falsches
        /// Schema). Der Anbieter könnte das korrigieren.
        case unusableAddress
        /// Eine eigene XMLTV-Adresse ist gesetzt, liegt auf DIESEM Gerät aber nicht vor.
        case customAddressMissingOnDevice
    }

    public let channelCount: Int
    public let programmeCount: Int
    public let epgSkipped: Bool
    /// Nur gesetzt, wenn `epgSkipped` ohne Teilfehler zustande kam — sonst `nil`. Der Xtream-Pfad
    /// lässt es bewusst leer: Dort geht jeder EPG-Fehlschlag zusätzlich als `.epg`-Teilfehler
    /// hinaus und landet damit in der Teilfehler-Formulierung, nicht in diesem Hinweis.
    public let epgSkipReason: EPGSkipReason?
    public let partialFailures: Set<ImportStage>

    public init(
        channelCount: Int, programmeCount: Int, epgSkipped: Bool,
        epgSkipReason: EPGSkipReason? = nil, partialFailures: Set<ImportStage> = []
    ) {
        self.channelCount = channelCount
        self.programmeCount = programmeCount
        self.epgSkipped = epgSkipped
        self.epgSkipReason = epgSkipReason
        self.partialFailures = partialFailures
    }
}

/// Import-Koordinator: liest eine `Source` (M3U-URL oder Xtream) über die injizierten
/// Abhängigkeiten ein und schreibt Kanäle (+ EPG) in den lokalen Cache. Der einzige Ort in
/// `IPTVSync`, der Netz-I/O auslöst — `IPTVParsing`/`IPTVProviders` selbst bleiben rein
/// (siehe Architecture.md I/O-Grenze).
public struct SourceImporter: Sendable {
    let transport: HTTPTransport
    let store: any CredentialStoring
    let cache: ChannelCacheRepository
    let logger = Log.sourceImporter

    /// Batch-Granularität für `.stageProgress`-Events (siehe `ChannelCacheRepository.
    /// replaceChannels`/`replaceProgrammes(streamingFrom:)`). Bewusst NICHT Teil des öffentlichen
    /// `init` — Produktionscode bekommt den unveränderten Default (2000, wie das Cache-Batching
    /// selbst); Tests (`@testable import IPTVSync`) überschreiben ihn, um deterministische
    /// Progress-Sequenzen ohne zehntausende Fixture-Zeilen zu erzeugen (B-414 TDD).
    var batchSize = 2000

    /// Sperre gegen die nebenläufige Serien-Heilung (B-609) — siehe
    /// `SeriesDirectoryHealCoordinator.importing`. Bewusst NICHT Teil des öffentlichen `init`:
    /// Produktionscode nimmt den gemeinsamen Coordinator, Tests setzen eine eigene Instanz ein
    /// (Muster wie `batchSize` oben).
    var healCoordinator = SeriesDirectoryHealCoordinator.shared

    /// **Die Naht für den M3U-Playlist-Download über eine Hintergrund-Übertragung** (B-744).
    ///
    /// `nil` heißt: exakt der bisherige Weg über `HTTPTransport`, Byte für Byte. Genau daran hängt
    /// die Sicherheit dieses Umbaus — tvOS und sämtliche Tests laufen ohne gesetzte Naht und
    /// verhalten sich deshalb unverändert. Gesetzt wird sie ausschließlich vom iOS-App-Target.
    ///
    /// Anders als `batchSize` und `healCoordinator` ist sie Teil des öffentlichen `init`: Die
    /// beiden werden nur von Tests gesetzt, diese hier von der App — und die liegt in einem
    /// anderen Modul. Als Parameter mit Vorgabewert, damit kein bestehender Aufruf bricht.
    let playlistTransfer: (any PlaylistFileTransferring)?

    public init(
        transport: HTTPTransport,
        store: any CredentialStoring,
        cache: ChannelCacheRepository,
        playlistTransfer: (any PlaylistFileTransferring)? = nil
    ) {
        self.transport = transport
        self.store = store
        self.cache = cache
        self.playlistTransfer = playlistTransfer
    }

    /// Führt den vollständigen Import einer Quelle aus: Live-Kanäle zuerst (Pflicht), dann VOD/
    /// Serien/EPG unabhängig voneinander (best-effort). Wirft nur, wenn schon die Live-Stufe
    /// scheitert; ein Fehlschlag in VOD/Serien/EPG landet in `ImportSummary.partialFailures`, die
    /// jeweils übrigen Stufen bleiben davon unberührt im Cache.
    ///
    /// Klammert den gesamten Lauf in ein Import-Fenster (B-609): Solange es
    /// offen ist, heilt niemand nebenher das Serien-Verzeichnis dieser Quelle und stempelt damit
    /// einen halb geschriebenen Bestand als gültig. Das Fenster schließt auf JEDEM Ausgang —
    /// Erfolg, Fehler und Abbruch —, sonst bliebe die Heilung dieser Quelle für den Rest der
    /// Sitzung blockiert. Kein `defer`: Das Schließen ist ein `await` auf einen Aktor, und das
    /// geht in `defer` nicht; ein `Task { }` dort wäre unstrukturiert und ohne garantierte
    /// Reihenfolge.
    public func `import`(
        _ source: SourceSnapshot,
        onEvent: ImportProgressHandler? = nil
    ) async throws -> ImportSummary {
        // B-788: Ein Zähler je LAUF, nicht je Importeur — siehe `ImportTimingRecorder`. Er startet
        // seine Uhr hier und nicht im `ImportFlowController`: Der wartet davor noch auf einen
        // etwaigen Vorgänger-Lauf, und dessen Restlaufzeit gehört in keine Importmessung.
        try await self.import(
            source,
            timing: ImportTimingRecorder(sourceID: source.id, route: ImportTimingRoute(source.kind)),
            onEvent: onEvent
        )
    }

    /// Derselbe Import mit **vorgegebenem** Zähler — modulintern, damit ein Test die gemessenen
    /// Phasen prüfen kann, ohne dass der Produktionsweg dafür eine Naht bekommt (Muster wie
    /// `batchSize` und `healCoordinator`). Produktionscode ruft ausschließlich die Fassung darüber.
    func `import`(
        _ source: SourceSnapshot,
        timing: ImportTimingRecorder,
        onEvent: ImportProgressHandler? = nil
    ) async throws -> ImportSummary {
        // **Auch die Startabweisung bekommt ihre Zeile**: `allowOrThrow`
        // wirft, während ein Reset läuft — ein echter Fehlerpfad, der vor der Klammer darunter
        // lag und damit stumm blieb. Die Zusage lautet „genau eine Zeile je Lauf", und ein
        // abgewiesener Lauf ist einer. Bewusst ein eigener, winziger Bereich statt einer
        // gemeinsamen Klammer um alles: `endImport` darf hier NICHT laufen, das Importfenster ist
        // noch nicht geöffnet — und genau diese Asymmetrie wäre in einer gemeinsamen Klammer eine
        // Bedingung mehr, die ein späterer Umbau falsch bekommen kann.
        do {
            try ResetGate.allowOrThrow()
        } catch {
            timing.report(outcome: Self.timingOutcome(for: error))
            throw error
        }
        await healCoordinator.beginImport(sourceID: source.id)
        let summary: ImportSummary
        do {
            summary = try await runImport(source, timing: timing, onEvent: onEvent)
        } catch {
            await healCoordinator.endImport(sourceID: source.id)
            timing.report(outcome: Self.timingOutcome(for: error))
            throw error
        }
        // Ab hier ist das Import-Fenster geschlossen — **genau einmal**. Ein `do`, das
        // auch die Nacharbeit umschließt, hatte den Fehler: Wirft die letzte Prüfung unten, liefe
        // der `catch` und schlösse ein zweites Mal. Bei zwei gleichzeitigen Importen derselben
        // Quelle (zwei iPad-Fenster) zählte die `ImportActivityRegistry` dann zweimal herunter und
        // meldete „kein Import aktiv", während der andere noch schreibt — eine Heilung dürfte
        // gegen dessen halben Bestand laufen.
        await healCoordinator.endImport(sourceID: source.id)
        await refreshSeriesFavorites(sourceID: source.id)
        // Die letzte Prüfung steht UNMITTELBAR vor der Rückgabe, nicht davor:
        // `endImport` und das Nachziehen der Favoriten sind `await`-Punkte, die Quelle kann also
        // noch dazwischen verschwinden. Bis zur Rückgabe zeigt das Overlay „läuft" — ein Erfolg an
        // dieser Stelle wäre für den Nutzer ein Erfolg für eine gelöschte Quelle.
        do {
            try await ensureSourceExists(source.id)
        } catch {
            // Auch dieser späte Ausgang bekommt seine Messzeile (B-788): Der Lauf hat die volle
            // Arbeit geleistet und ist erst ganz am Ende gescheitert — ihn stumm zu lassen wäre
            // ausgerechnet beim teuersten Fehlschlag eine Lücke in der Messreihe.
            timing.report(outcome: Self.timingOutcome(for: error))
            throw error
        }
        timing.report(outcome: .ok)
        return summary
    }

    /// Wie ein geworfener Fehler in der Messzeile erscheint.
    ///
    /// Eigene Funktion statt eines Ausdrucks in `report`: Das ist die Regel, an der die Messreihe
    /// hängt, und eine Regel gehört prüfbar. Ein Abbruch, der als `fehler` gebucht würde, ließe
    /// später niemanden mehr erkennen, dass der Nutzer selbst gestoppt hat.
    static func timingOutcome(for error: Error) -> ImportTimingReport.Outcome {
        error is CancellationError ? .abbruch : .fehler
    }

    /// Zieht bereits umgeschriebene Serienfavoriten auf den frisch importierten Bestand nach
    /// (B-614, Stufe 2 — Begründung in `FavoriteEpisodeMigration`).
    ///
    /// **Warum hier und nicht in einem Lesepfad**: `FavoriteChannel` wandert über
    /// CloudKit, `CachedChannel` ist gerätelokal. Nur ein Gerät, das gerade frische Anbieterdaten
    /// gesehen hat, darf die synchronisierte Identität ändern — sonst schriebe ein Gerät mit
    /// altem Bestand die Korrektur eines anderen bei jedem Bildschirmaufbau zurück.
    ///
    /// **Nach `endImport`**, sonst schlüge die Import-Sperre der Migration zu und der Lauf wäre
    /// ein No-Op. Still-tolerant wie die Migration selbst: Favoriten sind Komfort, ein
    /// fehlgeschlagener Lauf darf einen erfolgreichen Import nicht in einen Fehler verwandeln —
    /// der nächste Import versucht es erneut.
    private func refreshSeriesFavorites(sourceID: UUID) async {
        let favorites = FavoriteRepository.make(modelContainer: cache.modelContainer)
        do {
            let refreshed = try await favorites.refreshMigratedSeriesFavorites(sourceID: sourceID)
            if refreshed > 0 {
                logger.info("Serienfavoriten nachgezogen: \(refreshed, privacy: .public) für Quelle \(sourceID, privacy: .public)")
            }
        } catch {
            logger.error("Nachziehen der Serienfavoriten fehlgeschlagen für Quelle \(sourceID, privacy: .public)")
        }
    }

    /// Wirft `ImportError.sourceRemoved`, wenn die Quelle nicht mehr existiert (B-616).
    ///
    /// **Warum das keine weitere Sperre ist.** Die Löschung verletzt keine Regel: Sie läuft
    /// ordentlich unter dem `SourceWriteGate`, reiht sich sauber ein und ist fertig, bevor die
    /// nächste Import-Stufe das freigewordene Tor betritt. Genau deshalb konnte eine Stufe danach
    /// eine vollständige Generation für eine bereits gelöschte Quelle schreiben — bei sechsstelligen
    /// Beständen mehrere hundert Megabyte, dazu eine wiederauferstandene `CachedSourceMeta`-Zeile,
    /// weil der Umschwenk sie bei Bedarf neu anlegt. **Und es heilt nie:** Verwaiste Generationen
    /// räumt erst der nächste Import DIESER Quelle, und der kommt für eine gelöschte nicht mehr.
    ///
    /// Es fehlte also keine Sperre, sondern eine Lebensdauer-Prüfung.
    /// Modulintern statt `private`: Die Xtream-Stufen liegen in einer eigenen Datei (SE-0169).
    func ensureSourceExists(_ sourceID: UUID) async throws {
        let sources = SourceRepository.make(modelContainer: cache.modelContainer)
        guard try await sources.source(id: sourceID) != nil else {
            logger.info("Import beendet: Quelle \(sourceID, privacy: .public) wurde inzwischen gelöscht")
            throw ImportError.sourceRemoved
        }
    }

    private func runImport(
        _ source: SourceSnapshot,
        timing: ImportTimingRecorder,
        onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        try await ensureSourceExists(source.id)
        switch source.kind {
        case .m3uURL:
            return try await importM3U(source, timing: timing, onEvent: onEvent)
        case .xtream:
            return try await importXtream(source, timing: timing, onEvent: onEvent)
        case .stalker:
            // Stalker-Quellen sind aktuell nur im Anlegen-Flow wählbar (Backlog), noch kein
            // Import-Pfad definiert — bewusst kein stiller No-Op, sondern ein klarer Fehler.
            throw ImportError.invalidURL
        }
    }

    // MARK: - M3U

    private func importM3U(
        _ source: SourceSnapshot, timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        onEvent?(.stageStarted(.channels))
        try Task.checkCancellation()

        let (payload, url) = try loadM3UAccess(source)

        // B-708: Der Abdruck der Playlist-Adresse — nie die Adresse selbst (ADR 0002). Er dient
        // seit B-744 zwei Zwecken: Der Katalog erkennt an ihm, ob die Quelle inzwischen auf eine
        // ANDERE Playlist zeigt, und die Ablage der Hintergrund-Übertragung bindet ihre Datei
        // daran. Einmal berechnet, damit beide dieselbe Antwort benutzen.
        let playlistDigest = ImportMapping.stableDigest(url.absoluteString)

        // B-905 PR 5a (Fix-Plan F3, I2): Die Reihenfolge der Vollimporte steht VOR dem Playlist-Abruf fest.
        // Eines der drei Schalter-Einträge des Kopf-Mechanismus; geschlossen gibt es kein Ticket.
        let headerTicket: UInt64? = cache.sourcesGateIsOpen ? EPGHeaderLedger.issueTicket() : nil

        let playlist = try await loadAndParsePlaylist(
            sourceID: source.id, url: url, playlistDigest: playlistDigest, timing: timing
        )

        let channels = timing.measureSync(stage: .channels, phase: .umformen) {
            // B-893: Einträge mit Playlist-Headern werden ohne gespeicherte Adresse abgelegt.
            let hinted = playlist.requestHints
            return playlist.items.map { ImportMapping.m3uItem($0, hasRequestHints: hinted[$0.url] != nil) }
        }
        try Task.checkCancellation()
        do {
            try await timing.measure(stage: .channels, phase: .schreiben) {
                try await cache.replaceChannels(
                    sourceID: source.id, channels,
                    playlistIdentity: playlistDigest,
                    batchSize: batchSize,
                    onBatch: stageProgressCallback(.channels, onEvent: onEvent)
                )
            }
        } catch is CancellationError {
            // B-617: Seit die Kanal-Stufe unter dem Quellen-Schreibtor läuft, kann sie beim WARTEN
            // abgebrochen werden — vorher war `CancellationError` hier unmöglich. Als
            // `ImportError.parse` verpackt meldete die Oberfläche dem Nutzer „Playlist konnte nicht
            // gelesen werden" für einen Lauf, den er selbst abgebrochen hat. Dieselbe Trennung wie
            // in der Xtream-Live-Stufe.
            throw CancellationError()
        } catch ImportError.sourceRemoved {
            // B-616: Dasselbe Argument — die Quelle wurde gelöscht, das ist kein Lesefehler.
            // Ihre abgelegte Playlist gehört jetzt niemandem mehr.
            await discardStagedPlaylist(sourceID: source.id)
            throw ImportError.sourceRemoved
        } catch {
            throw ImportError.parse(error)
        }
        // Ab hier sind die Kanäle geschrieben — die Datei ist verbraucht. Bewusst NICHT im
        // Abbruchzweig darüber: Nach einem Abbruch ist sie noch etwas wert, ein erneuter Anlauf
        // spart sich damit die ganze Übertragung.
        await discardStagedPlaylist(sourceID: source.id)
        timing.note(stage: .channels, count: channels.count)
        onEvent?(.stageCompleted(.channels, count: channels.count))

        logger.info("M3U-Import erfolgreich: \(channels.count, privacy: .public) Kanäle für Quelle \(source.id, privacy: .public)")

        onEvent?(.stageStarted(.epg))

        return try await runM3UEPGStage(
            M3UEPGStageRequest(
                playlistURL: url,
                customAddress: payload.epgOverrideURL,
                overrideExpected: source.epgOverrideSetAt != nil,
                rawEPGAddress: playlist.epgURL,
                channelCount: channels.count,
                sourceID: source.id,
                source: source,
                playlistDigest: playlistDigest,
                headerTicket: headerTicket
            ),
            timing: timing,
            onEvent: onEvent
        )
    }

    /// Holt die Playlist und zerlegt sie — die beiden ersten Messphasen der Live-Stufe (B-788).
    ///
    /// Eigene Funktion, damit `importM3U` unter SwiftLints `function_body_length`-Schwelle bleibt;
    /// dieselbe Auslagerung wie `loadM3UAccess` darunter. Verhalten unverändert: Eine Playlist, die
    /// sich nicht lesen lässt, ist beweisbar unbrauchbar und verlässt deshalb auch die Ablage.
    ///
    /// **`holen` enthält auf dem iPhone mehr als Netzzeit:** Dort läuft der Download über eine
    /// Hintergrund-Übertragung (B-744) samt der Wartezeit, bis das System sie startet; auf Apple TV
    /// ist es der direkte Abruf. Aus Sicht des Wartenden ist beides „Holen" — die Trennung leistet
    /// erst der Vergleichslauf auf der anderen Plattform (Plan, Risiko 1).
    private func loadAndParsePlaylist(
        sourceID: UUID, url: URL, playlistDigest: String, timing: ImportTimingRecorder
    ) async throws -> ParsedM3UPlaylist {
        let data = try await timing.measure(stage: .channels, phase: .holen) {
            try await loadPlaylist(sourceID: sourceID, url: url, playlistDigest: playlistDigest)
        }
        do {
            return try timing.measureSync(stage: .channels, phase: .lesen) {
                try M3UParser().parsePlaylist(data)
            }
        } catch {
            logger.error("M3U-Parse fehlgeschlagen für Quelle \(sourceID, privacy: .public)")
            await discardStagedPlaylist(sourceID: sourceID)
            throw ImportError.parse(error)
        }
    }

    func loadM3UAccess(_ source: SourceSnapshot) throws -> (M3UCredentialPayload, URL) {
        let payload: M3UCredentialPayload
        do {
            payload = try ProviderAccess.m3uPayload(source: source, store: store)
        } catch M3UAccessError.missingCredential {
            throw ImportError.missingCredential
        } catch {
            throw ImportError.invalidURL
        }
        // B-765: einzige Schema-Prüfung statt der vorherigen `url.scheme != nil` — dieselbe
        // Regel wie `SourceFormLogic.isValidHTTPURL` und `CredentialPairingStore`.
        guard let url = M3UEPGAddressResolution.validHTTPURL(payload.playlistURL) else {
            throw ImportError.invalidURL
        }
        return (payload, url)
    }

    // MARK: - Gemeinsame Helfer

    /// Baut den `onBatch`-Callback für eine Kanal-Stufe (B-414) — als eigenständige Methode statt
    /// lokal in `importXtream`/`importM3U` verschachtelt, damit deren Funktionslänge unter
    /// SwiftLints harter `function_body_length`-Schwelle bleibt.
    func stageProgressCallback(
        _ stage: ImportStage, onEvent: ImportProgressHandler?
    ) -> @Sendable (Int) -> Void {
        { count in onEvent?(.stageProgress(stage, count: count)) }
    }

    /// Baut die category_id→Anzeigename-Zuordnung aus einer Kategorien-Antwort.
    func categoryNameMap(_ categories: [XtreamCategory]) -> [String: String] {
        categories.reduce(into: [:]) { map, category in
            guard let id = category.categoryID, let name = category.categoryName else { return }
            map[id] = name
        }
    }

    func fetch(_ url: URL) async throws -> Data {
        do {
            return try await transport.data(url)
        } catch {
            // **Abbruch vor Fehler** (B-612 PR 3). Wird die Aufgabe während eines Netzabrufs
            // abgebrochen, meldet URLSession das als `URLError(.cancelled)` — nicht als
            // `CancellationError`. Ohne diese Unterscheidung würde ein Abbruch als Netzwerkfehler
            // weitergereicht: Der Nutzer bekäme für seinen eigenen Abbruch eine Fehlermeldung, und
            // eine Warteschlange bilanzierte ihn als Fehlschlag.
            //
            // Geprüft wird der Task-Zustand und nicht bloß der Fehlercode: Ein Server kann eine
            // Verbindung ebenfalls abbrechen, ohne dass der Nutzer etwas getan hat — das ist ein
            // echter Netzwerkfehler und soll einer bleiben.
            if Task.isCancelled { throw CancellationError() }
            // Nur den sanitierten Code weiterreichen — der rohe URLError trägt die (ggf.
            // token-behaftete) URL im userInfo, siehe ImportError.network.
            throw ImportError.network((error as? URLError)?.code)
        }
    }
}
