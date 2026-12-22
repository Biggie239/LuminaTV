import Foundation
import IPTVModels

/// Was beim Ablegen des Plakat-Kopfes schiefgehen kann. Bewusst ohne Ursachentext (Muster
/// `TrendingListFileStoreError`) — der Aufrufer protokolliert nur, ein voller Gerätespeicher bleibt
/// für die Anzeige folgenlos.
public struct CatalogHeroFileStoreError: Error, Sendable, Equatable {
    public init() {}
}

/// Der Kopf trägt eine Adresse mit Zugangsdaten oder Query und wird nicht abgelegt
/// (`CatalogHeroPersistence`). Bewusst ohne Adressinhalt.
public struct CatalogHeroNotPersistable: Error, Sendable, Equatable {
    public init() {}
}

/// Die Marke eines Schreibauftrags (`CatalogHeroFileStore.currentTicket()`). Sie wird beim Start
/// eines Aufbaus geholt und beim Schreiben unverändert durchgereicht.
public struct CatalogHeroWriteTicket: Sendable, Equatable {
    fileprivate let value: Int
    /// Fortlaufende Nummer des Auftrags: Ein später begonnener trägt die jüngere Auswahl des Nutzers.
    fileprivate let order: Int
    /// Stand der Quellenbereinigungen beim Holen (B-985): Eine danach bestätigte Löschung der eigenen Quelle entwertet das Ticket.
    fileprivate let removals: Int
}

/// Ein später begonnener Auftrag hat diese Datei schon geschrieben oder entfernt (B-980).
public struct CatalogHeroSuperseded: Error, Sendable, Equatable {
    public init() {}
}

/// Das Ticket stammt aus der Zeit vor einem App-Reset (`invalidateTickets()`).
public struct CatalogHeroTicketRevoked: Error, Sendable, Equatable {
    public init() {}
}

/// Der Inhalt einer Kopf-Datei.
public struct CatalogHeroCacheFile: Codable, Sendable, Equatable {
    public let key: CatalogHeroCacheKey
    public let builtAt: Date
    public let slides: [CatalogHeroSlideModel]

    public init(key: CatalogHeroCacheKey, builtAt: Date, slides: [CatalogHeroSlideModel]) {
        self.key = key
        self.builtAt = builtAt
        self.slides = slides
    }
}

/// **Ablage des fertigen Plakat-Kopfes** je (Quelle, Art), außerhalb von CloudKit (Architekturregel
/// 3). Muster `TrendingListFileStore`: Wurzelverzeichnis injiziert, atomar geschrieben, jeder
/// Lesefehler endet in `nil` statt in einem Wurf.
///
/// **Die Fassung steht im Dateinamen** (`catalog-hero-v7-…`, Muster `topshelf-stage-v1.json`): Eine
/// künftige Fassung liest die alten Dateien gar nicht erst an, und eigene Dateien der
/// Vorgängerfassungen (`catalog-hero-v1-…` bis `catalog-hero-v6-…`) werden beim nächsten Schreiben geräumt, alles Fremde
/// bleibt liegen.
///
/// **Das ist der eine Weg, gespeicherte Köpfe hart zu entwerten** (kein Pflichtfeld im Schlüssel
/// daneben): Ändert sich, WAS ein Kopf zeigt, ohne dass sich sein Schlüssel ändert, hebt man die
/// Fassung an. v2 (B-822 PR 5a-2): Die Wertung kommt vom Anbieter statt von TMDB; v1-Dateien
/// trugen TMDB-Wertungen, auch für Serien. v3 (PR 5a-3): Plakate und Szenenbilder kommen von
/// TheTVDB; v2-Dateien tragen TMDB-Bilder, und ohne diese Hebung liehe der Kopf sie bei geänderter
/// Trendliste als `trendOnly` aus und zeigte sie sofort. v4 (Gerätetest 2026-10-15): Das Szenenbild
/// wird nach Format, Auflösung, Schrift und Sprache gewählt statt nur nach `score`; v3-Dateien tragen
/// Bilder nach der alten Regel. v5 (B-902 PR 4b): Plakate, Texte und Wertung kommen von TMDB; v4-Dateien
/// tragen TheTVDB-Bilder. v6 (B-975): Der Titel folgt der Regel der Detailseite; v5-Dateien tragen den
/// Katalognamen. v7 (B-972): Jeder Platz nennt das Werk seiner Angaben; v6-Dateien können zwei mischen. Der Neubau eines Kopfes liest nur Katalog
/// und Cache, er kostet keinen Netzabruf.
///
/// **Datumswerte werden in der Standardform kodiert** (Sekundenbruchteile bleiben erhalten), anders
/// als bei der Trendliste: `trendFetchedAt` im Schlüssel muss nach dem Rückweg exakt gleich sein,
/// sonst träfe die Datei nie.
public actor CatalogHeroFileStore {
    public static let directoryName = "CatalogHero"
    /// Höchstzahl Dateien im Ordner. Zwei Arten je Quelle, vier Quellen sind der Normalfall.
    public static let maxFileCount = 8

    private static let filePrefix = "catalog-hero-v7-"
    /// Fassungen, deren Dateien beim Schreiben geräumt werden (nur dieses exakte Namensmuster).
    private static let legacyPrefixes = [
        "catalog-hero-v1-", "catalog-hero-v2-", "catalog-hero-v3-", "catalog-hero-v4-", "catalog-hero-v5-",
        "catalog-hero-v6-"
    ]
    private static let fileSuffix = ".json"

    /// Öffentlich für den Reset: Der Ordner wird in `AppResetController.buildEngine` als Wurzel
    /// registriert.
    public nonisolated let directoryURL: URL
    /// Bestätigte Quellenbereinigungen (B-985): Zähler und je Quelle der Stand ihrer letzten Räumung. Sie entwerten nur die
    /// Tickets der geräumten Quellen, nicht die anderer.
    private var removalCount = 0
    private var removedAt: [UUID: Int] = [:]
    private var ticketCount = 0
    private var lastOrder = 0
    /// Je Datei die Nummer des Auftrags, der sie zuletzt verändert hat. Mehrere Schlüssel (andere
    /// Startauswahl, andere Ausblendung) teilen sich eine Datei; ohne diese Reihenfolge überschriebe
    /// oder löschte ein verspäteter alter Aufbau den jüngeren Stand.
    private var lastMutation: [String: Int] = [:]

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    /// iOS/iPadOS: Application Support. **tvOS: `.cachesDirectory`** — dort ist Application Support
    /// nicht dauerhaft beschreibbar zugesichert; der Kopf baut sich im Zweifel einfach neu.
    public static func productionDirectoryURL(fileManager: FileManager = .default) throws -> URL {
        #if os(tvOS)
        let base = FileManager.SearchPathDirectory.cachesDirectory
        #else
        let base = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        guard let root = fileManager.urls(for: base, in: .userDomainMask).first else {
            throw CatalogHeroFileStoreError()
        }
        return root.appending(path: directoryName, directoryHint: .isDirectory)
    }

    /// Die Marke für einen Aufbau. **Beim Start des Aufbaus holen, vor jeder Lesung:** Ein erst beim
    /// Schreiben geholtes Ticket wäre wertlos, denn dann sieht es den Reset schon als Vergangenheit.
    public func currentTicket() -> CatalogHeroWriteTicket {
        lastOrder += 1
        return CatalogHeroWriteTicket(value: ticketCount, order: lastOrder, removals: removalCount)
    }

    /// Wie viele Dateien die Auftragsliste gerade kennt (nur für Tests).
    var trackedFileCount: Int { lastMutation.count }

    /// Wurde die Quelle seit dem Ticket als tot bestätigt und geräumt (B-985)?
    private func isRemovedSince(_ ticket: CatalogHeroWriteTicket, _ sourceID: UUID) -> Bool {
        removedAt[sourceID, default: 0] > ticket.removals
    }

    private func isSuperseded(_ ticket: CatalogHeroWriteTicket, _ url: URL) -> Bool {
        ticket.order < lastMutation[url.lastPathComponent, default: 0]
    }

    /// Macht alle bisher ausgegebenen Tickets dauerhaft ungültig (App-Reset). Der Actor ist seriell
    /// und `write` hat kein `await`: Ein bereits laufendes Schreiben ist fertig, bevor diese
    /// Methode zurückkehrt (die Datei räumt danach der Reset); jedes Schreiben mit altem Ticket
    /// wird abgelehnt — auch dann, wenn es erst nach der Freigabe der Reset-Sperre ankommt.
    ///
    /// **Eine Barriere mit zwei Hälften:** Die Tickets sind die Hälfte im Datei-Actor, die Epoche
    /// im `CatalogHeroStore` die auf dem Hauptakteur. Beide werden gemeinsam hochgezählt (Reset
    /// und Quellenabgleich) und lassen einen Aufbau aus der Zeit davor weder merken noch schreiben.
    public func invalidateTickets() {
        ticketCount += 1
        lastMutation.removeAll()   // ältere Tickets sind ohnehin ungültig
    }

    /// Die gespeicherte Datei dieser (Quelle, Art) samt ihrem Schlüssel — der Aufrufer stuft sie ein
    /// (`CatalogHeroCacheKey.staleness`). Fehlende, kaputte oder andersgefasste Datei und eine
    /// Datei, deren Schlüssel nicht zur Datei gehört, enden in `nil`, nie in einem Wurf.
    public func stored(sourceID: UUID, kind: ChannelKind) -> CatalogHeroCacheFile? {
        guard let data = try? Data(contentsOf: fileURL(sourceID: sourceID, kind: kind)),
              let file = try? JSONDecoder().decode(CatalogHeroCacheFile.self, from: data),
              file.key.sourceID == sourceID, file.key.kind == kind
        else { return nil }
        return file
    }

    /// Schreibt atomar, legt den Ordner bei Bedarf an, räumt Dateien fremden Namensmusters und
    /// verdrängt über den Deckel hinaus die ältesten nach `builtAt`. Ein Fehler wird geworfen; der
    /// Aufrufer protokolliert ihn nur.
    ///
    /// **Sperren an der Schreibgrenze, keine am Aufrufer:**
    /// - `CatalogHeroNotPersistable`, wenn eine Adresse nicht sauber ist.
    /// - `CatalogHeroTicketRevoked`, wenn das Ticket aus der Zeit vor einem Reset stammt. Das
    ///   Ticket trägt die Zusage: Es bleibt auch nach der Freigabe der Reset-Sperre ungültig.
    /// - `CatalogHeroSuperseded`, wenn ein später begonnener Auftrag diese Datei schon verändert hat.
    /// - `ActivityQuiesced`, solange ein App-Reset läuft (`ResetGate`) — zweite Sicherung; eine
    ///   Momentaufnahme, die nach dem Reset wieder aufgeht, trägt die Zusage nicht allein.
    public func write(
        slides: [CatalogHeroSlideModel], key: CatalogHeroCacheKey, ticket: CatalogHeroWriteTicket,
        builtAt: Date = Date()
    ) throws {
        guard ticket.value == ticketCount, !isRemovedSince(ticket, key.sourceID) else { throw CatalogHeroTicketRevoked() }
        guard CatalogHeroPersistence.isPersistable(slides) else { throw CatalogHeroNotPersistable() }
        try ResetGate.allowOrThrow()
        let target = fileURL(sourceID: key.sourceID, kind: key.kind)
        guard !isSuperseded(ticket, target) else { throw CatalogHeroSuperseded() }
        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(
                CatalogHeroCacheFile(key: key, builtAt: builtAt, slides: slides)
            )
            try data.write(to: target, options: .atomic)
            lastMutation[target.lastPathComponent] = ticket.order
            tidy(keeping: target)
        } catch let refusal as ActivityQuiesced {
            throw refusal
        } catch {
            throw CatalogHeroFileStoreError()
        }
    }

    /// B-980: Entfernt die Datei, wenn der aktuelle Stand einen **nachweislich leeren** Kopf ergibt.
    /// Bliebe sie liegen, zeigte jeder Start erneut Plätze, die es nach der heutigen Auswahl nicht mehr
    /// gibt. Es gelten dieselben Sperren wie beim Schreiben: Ein Ticket von vor einem Reset, ein
    /// laufender Reset und ein überholter Auftrag tun nichts.
    public func remove(sourceID: UUID, kind: ChannelKind, ticket: CatalogHeroWriteTicket) {
        let target = fileURL(sourceID: sourceID, kind: kind)
        guard ticket.value == ticketCount, !isRemovedSince(ticket, sourceID), ResetGate.refuse() == nil,
              !isSuperseded(ticket, target) else { return }
        try? FileManager.default.removeItem(at: target)
        lastMutation[target.lastPathComponent] = ticket.order
    }

    /// Die Quellen, für die eine Datei im Ordner liegt (nur aktuelles Namensmuster). Der Abgleich
    /// nimmt sie als Kandidaten, bevor er die lebende Quellenmenge liest.
    public func sourceIDsOnDisk() -> Set<UUID> {
        Set(entries().compactMap { Self.sourceID(fromFileName: $0.lastPathComponent) })
    }

    /// **Räumt die Dateien toter Quellen:** Dateien der Quellen in `deadSourceIDs` werden gelöscht,
    /// alle anderen bleiben unberührt — auch Dateien, die erst nach dem Kandidaten-Schnappschuss
    /// des Aufrufers entstanden sind (eine gerade neu angelegte Quelle behält ihren Kopf). Mit
    /// `invalidateTickets` zählt dieselbe Methode vorher den Ticketzähler hoch — ein einziger
    /// serieller Abschnitt, also ohne Fenster dazwischen. Dateien fremden Namensmusters bleiben
    /// Sache des Aufräumens beim Schreiben. Best-effort: Es gibt nichts zu werfen.
    ///
    /// `confirmingDead` (B-985): bestätigt die toten Quellen unmittelbar vor dem Löschen, im selben seriellen Abschnitt (ohne
    /// Wartepunkt; ein Schreiben dieses Speichers kann nicht dazwischen). Gelöscht und entwertet wird nur, was es bestätigt;
    /// bestätigt es nichts, bleibt alles unberührt, auch die Tickets. Ohne Angabe gilt `deadSourceIDs` wie bisher.
    public func reconcile(
        removing deadSourceIDs: Set<UUID>, invalidateTickets: Bool,
        confirmingDead: (@Sendable (Set<UUID>) -> Set<UUID>)? = nil
    ) {
        var dead = deadSourceIDs
        if let confirmingDead {
            // Mit Gegenprüfung: nur die bestätigten Quellen räumen und nur deren Tickets entwerten (B-985).
            dead = confirmingDead(deadSourceIDs)
            guard !dead.isEmpty else { return }
            if invalidateTickets {
                removalCount += 1
                for sourceID in dead { removedAt[sourceID] = removalCount }
            }
        } else if invalidateTickets {
            ticketCount += 1
            lastMutation.removeAll()   // ältere Tickets sind ohnehin ungültig
        }
        for url in entries() {
            guard let sourceID = Self.sourceID(fromFileName: url.lastPathComponent),
                  dead.contains(sourceID)
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Aufräumen

    /// Räumt nach einem Schreiben: **eigene** Dateien älterer Fassung weg (streng geprüftes Muster,
    /// nur reguläre Dateien), dann die Überzähligen der aktuellen Fassung nach `builtAt`. Die gerade
    /// geschriebene Datei bleibt immer. Alles Fremde — unbekannte Dateien, Verzeichnisse, symbolische
    /// Links — bleibt unberührt: Der Ordner gehört der App, aber ein Fund darin ist kein Beweis,
    /// dass er von ihr stammt. Alles best-effort — ein Fehler hier macht das erfolgreiche Schreiben
    /// nicht rückgängig.
    private func tidy(keeping written: URL) {
        var others: [(url: URL, builtAt: Date)] = []
        for url in entries() where url.lastPathComponent != written.lastPathComponent {
            if Self.isCurrentName(url.lastPathComponent) {
                others.append((url, builtAt(of: url)))
            } else if Self.isLegacyName(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        // Neueste zuerst; unlesbare Dateien tragen `distantPast` und fliegen zuerst.
        others.sort { $0.builtAt > $1.builtAt }
        for stale in others.dropFirst(Self.maxFileCount - 1) {
            try? FileManager.default.removeItem(at: stale.url)
        }
    }

    /// Nur **reguläre Dateien** — Verzeichnisse und symbolische Links (auch auf Dateien) zählen
    /// nicht und werden nie gelesen, gezählt oder gelöscht.
    private func entries() -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: keys
        )) ?? []
        return urls.filter {
            let values = try? $0.resourceValues(forKeys: Set(keys))
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
    }

    private func builtAt(of url: URL) -> Date {
        struct Header: Decodable { let builtAt: Date }
        guard let data = try? Data(contentsOf: url),
              let header = try? JSONDecoder().decode(Header.self, from: data)
        else { return .distantPast }
        return header.builtAt
    }

    private func fileURL(sourceID: UUID, kind: ChannelKind) -> URL {
        directoryURL.appending(path: Self.fileName(sourceID: sourceID, kind: kind))
    }

    private static func fileName(sourceID: UUID, kind: ChannelKind) -> String {
        "\(filePrefix)\(sourceID.uuidString)-\(kind.rawValue)\(fileSuffix)"
    }

    /// `catalog-hero-v7-<UUID>-<vod|series>.json` — sonst gehört die Datei nicht zur aktuellen
    /// Fassung.
    private static func isCurrentName(_ name: String) -> Bool {
        sourceID(fromFileName: name) != nil
    }

    /// Eine Datei der früheren Fassung, die die App selbst geschrieben hat: genau
    /// `catalog-hero-v1-…` bis `catalog-hero-v6-<UUID>-<vod|series>.json`. Nur sie räumt `tidy` weg.
    private static func isLegacyName(_ name: String) -> Bool {
        legacyPrefixes.contains { sourceID(fromFileName: name, prefix: $0) != nil }
    }

    /// Die Quelle aus einem Dateinamen des aktuellen Musters; `nil` für jeden anderen Namen.
    private static func sourceID(fromFileName name: String) -> UUID? {
        sourceID(fromFileName: name, prefix: filePrefix)
    }

    private static func sourceID(fromFileName name: String, prefix: String) -> UUID? {
        guard name.hasPrefix(prefix), name.hasSuffix(fileSuffix) else { return nil }
        let middle = name.dropFirst(prefix.count).dropLast(fileSuffix.count)
        for kind in [ChannelKind.vod, .series] where middle.hasSuffix("-\(kind.rawValue)") {
            return UUID(uuidString: String(middle.dropLast(kind.rawValue.count + 1)))
        }
        return nil
    }
}
