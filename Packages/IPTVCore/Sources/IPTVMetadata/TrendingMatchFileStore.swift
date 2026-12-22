import Foundation
import IPTVModels
import IPTVSync

/// Was beim Ablegen des Abgleichs schiefgehen kann. Bewusst ohne Ursachentext (Muster
/// `CatalogHeroFileStoreError`) — der Aufrufer protokolliert nur, ein voller Gerätespeicher bleibt
/// für die Anzeige folgenlos.
public struct TrendingMatchFileStoreError: Error, Sendable, Equatable {
    public init() {}
}

/// Die Marke eines Schreibauftrags (`TrendingMatchFileStore.currentTicket()`). Sie wird beim Start
/// eines Abgleichs geholt und beim Schreiben unverändert durchgereicht.
public struct TrendingMatchWriteTicket: Sendable, Equatable {
    fileprivate let value: Int
    /// Stand der Quellenbereinigungen beim Holen (B-985): Eine danach bestätigte Löschung der eigenen Quelle entwertet das Ticket.
    fileprivate let removals: Int
}

/// Das Ticket stammt aus der Zeit vor einem App-Reset oder vor dem Abgleich um eine gelöschte
/// Quelle (`invalidateTickets()`, `reconcile(removing:invalidateTickets:)`).
public struct TrendingMatchTicketRevoked: Error, Sendable, Equatable {
    public init() {}
}

/// Der Inhalt einer Abgleich-Datei.
public struct TrendingMatchFile: Codable, Sendable, Equatable {
    public let key: TrendingMatchKey
    public let builtAt: Date
    public let record: TrendingMatchRecord

    public init(key: TrendingMatchKey, builtAt: Date, record: TrendingMatchRecord) {
        self.key = key
        self.builtAt = builtAt
        self.record = record
    }
}

/// **Ablage des Beliebt-Abgleichs** je Quelle (B-826), außerhalb von CloudKit (Architekturregel 3).
/// Muster `CatalogHeroFileStore`: Wurzelverzeichnis injiziert, atomar geschrieben, jeder Lesefehler
/// endet in `nil` statt in einem Wurf, Ticket gegen den App-Reset, `ResetGate` an der Schreibgrenze.
///
/// **Eine Datei je Quelle, ganz oder gar nicht gültig** (E4): Filme und Serien teilen sich einen
/// Schlüssel. Die Datei enthält nur Kennungen (`TrendingMatchRecord`), deshalb braucht sie keine
/// Adressprüfung.
///
/// **Die Fassung steht im Dateinamen** (`trending-matches-v3-…`): Eine künftige Fassung liest die
/// alten Dateien gar nicht erst an. `v1` trug TheTVDB-Nummern (B-902 PR 6: Fassung gehoben, die
/// Nummern der TMDB-Liste sind ein anderer Raum); diese Dateien werden nie gelesen und beim Start
/// sowie beim nächsten Schreiben gelöscht (`removeLegacyFiles`).
///
/// **Datumswerte werden in der Standardform kodiert** (Sekundenbruchteile bleiben erhalten):
/// `listFetchedAt` im Schlüssel muss nach dem Rückweg exakt gleich sein, sonst träfe die Datei nie.
public actor TrendingMatchFileStore {
    public static let directoryName = "TrendingMatches"
    /// Höchstzahl Dateien im Ordner. Vier Quellen sind der Normalfall.
    public static let maxFileCount = 8

    private static let filePrefix = "trending-matches-v3-"
    /// v1: TheTVDB-Nummern; v2: TMDB-Nummern, aber mit dem früheren Titelrückfall, der eine widersprechende
    /// Anbieter-Kennung zuließ (B-902 PR 6) — beide nur noch zum Löschen, nie gelesen.
    private static let legacyFilePrefixes = ["trending-matches-v1-", "trending-matches-v2-"]
    private static let fileSuffix = ".json"

    /// Öffentlich für den Reset: Der Ordner wird in `AppResetController.buildEngine` als Wurzel
    /// registriert — in `roots` UND `catalogRoots`, weil ein Abgleich Kataloginhalt einer Quelle ist.
    public nonisolated let directoryURL: URL
    /// Bestätigte Quellenbereinigungen (B-985): Zähler und je Quelle der Stand ihrer letzten Räumung. Sie entwerten nur die
    /// Tickets der geräumten Quellen, nicht die anderer.
    private var removalCount = 0
    private var removedAt: [UUID: Int] = [:]
    private var ticketCount = 0

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    /// iOS/iPadOS: Application Support. **tvOS: `.cachesDirectory`** (wie der Plakat-Kopf) — dort ist
    /// Application Support nicht dauerhaft beschreibbar zugesichert; der Abgleich baut sich im
    /// Zweifel einfach neu.
    public static func productionDirectoryURL(fileManager: FileManager = .default) throws -> URL {
        #if os(tvOS)
        let base = FileManager.SearchPathDirectory.cachesDirectory
        #else
        let base = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        guard let root = fileManager.urls(for: base, in: .userDomainMask).first else {
            throw TrendingMatchFileStoreError()
        }
        return root.appending(path: directoryName, directoryHint: .isDirectory)
    }

    /// Die Marke für einen Abgleich. **Beim Start holen, vor jeder Lesung:** Ein erst beim Schreiben
    /// geholtes Ticket sähe den Reset schon als Vergangenheit.
    public func currentTicket() -> TrendingMatchWriteTicket {
        TrendingMatchWriteTicket(value: ticketCount, removals: removalCount)
    }

    /// Macht alle bisher ausgegebenen Tickets dauerhaft ungültig (App-Reset). Der Actor ist seriell
    /// und `write` hat kein `await`: Ein bereits laufendes Schreiben ist fertig, bevor diese
    /// Methode zurückkehrt; jedes Schreiben mit altem Ticket wird abgelehnt — auch nach der
    /// Freigabe der Reset-Sperre.
    public func invalidateTickets() {
        ticketCount += 1
    }

    /// Die gespeicherte Datei dieser Quelle samt ihrem Schlüssel — der Aufrufer vergleicht ihn mit
    /// dem aktuellen. Fehlende, kaputte oder andersgefasste Datei und eine Datei, deren Schlüssel
    /// nicht zur Datei gehört, enden in `nil`, nie in einem Wurf.
    public func stored(sourceID: UUID) -> TrendingMatchFile? {
        guard let data = try? Data(contentsOf: fileURL(sourceID: sourceID)),
              let file = try? JSONDecoder().decode(TrendingMatchFile.self, from: data),
              file.key.sourceID == sourceID
        else { return nil }
        return file
    }

    /// Schreibt atomar, legt den Ordner bei Bedarf an und verdrängt über den Deckel hinaus die
    /// ältesten nach `builtAt`. Ein Fehler wird geworfen; der Aufrufer protokolliert ihn nur.
    ///
    /// **Sperren an der Schreibgrenze, keine am Aufrufer:**
    /// - `TrendingMatchTicketRevoked`, wenn das Ticket aus der Zeit vor einem Reset oder dem
    ///   Abgleich um eine gelöschte Quelle stammt. Das Ticket bleibt auch nach der Freigabe der
    ///   Reset-Sperre ungültig.
    /// - `ActivityQuiesced`, solange ein App-Reset läuft (`ResetGate`) — zweite Sicherung.
    public func write(
        record: TrendingMatchRecord, key: TrendingMatchKey, ticket: TrendingMatchWriteTicket,
        builtAt: Date = Date()
    ) throws {
        guard ticket.value == ticketCount, removedAt[key.sourceID, default: 0] <= ticket.removals else {
            throw TrendingMatchTicketRevoked()
        }
        try ResetGate.allowOrThrow()
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let target = fileURL(sourceID: key.sourceID)
            let data = try JSONEncoder().encode(
                TrendingMatchFile(key: key, builtAt: builtAt, record: record)
            )
            try data.write(to: target, options: .atomic)
            tidy(keeping: target)
        } catch let refusal as ActivityQuiesced {
            throw refusal
        } catch {
            throw TrendingMatchFileStoreError()
        }
    }

    /// Löscht die Dateien früherer Fassungen (`trending-matches-v1-<UUID>.json`; Aufruf bei jedem Start).
    /// Idempotent und best-effort. Berührt nur Namen genau dieses Musters — Dateien der aktuellen
    /// Fassung, Fremdes, Verzeichnisse und symbolische Links bleiben.
    public func removeLegacyFiles() {
        for url in entries() where Self.isLegacyName(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Die Quellen, für die eine Datei im Ordner liegt. Der Abgleich nimmt sie als Kandidaten, bevor
    /// er die lebende Quellenmenge liest.
    public func sourceIDsOnDisk() -> Set<UUID> {
        Set(entries().compactMap { Self.sourceID(fromFileName: $0.lastPathComponent) })
    }

    /// **Räumt die Dateien toter Quellen:** Dateien der Quellen in `deadSourceIDs` werden gelöscht,
    /// alle anderen bleiben unberührt — auch Dateien, die erst nach dem Kandidaten-Schnappschuss des
    /// Aufrufers entstanden sind. Mit `invalidateTickets` zählt dieselbe Methode vorher den
    /// Ticketzähler hoch — ein einziger serieller Abschnitt, also ohne Fenster dazwischen.
    /// Best-effort: Es gibt nichts zu werfen.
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
        }
        for url in entries() {
            guard let sourceID = Self.sourceID(fromFileName: url.lastPathComponent),
                  dead.contains(sourceID)
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Aufräumen

    /// Räumt nach einem Schreiben die Überzähligen der aktuellen Fassung nach `builtAt`. Die gerade
    /// geschriebene Datei bleibt immer. Alles Fremde — unbekannte Dateien, Verzeichnisse,
    /// symbolische Links — bleibt unberührt. Best-effort.
    private func tidy(keeping written: URL) {
        removeLegacyFiles()
        var others: [(url: URL, builtAt: Date)] = []
        for url in entries() where url.lastPathComponent != written.lastPathComponent {
            guard Self.sourceID(fromFileName: url.lastPathComponent) != nil else { continue }
            others.append((url, builtAt(of: url)))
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

    private func fileURL(sourceID: UUID) -> URL {
        directoryURL.appending(path: "\(Self.filePrefix)\(sourceID.uuidString)\(Self.fileSuffix)")
    }

    /// `trending-matches-v3-<UUID>.json` — sonst gehört die Datei nicht zur aktuellen Fassung.
    private static func sourceID(fromFileName name: String) -> UUID? {
        sourceID(fromFileName: name, prefix: filePrefix)
    }

    private static func sourceID(fromFileName name: String, prefix: String) -> UUID? {
        guard name.hasPrefix(prefix), name.hasSuffix(fileSuffix) else { return nil }
        return UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(fileSuffix.count)))
    }

    /// Genau `trending-matches-v1-`/`v2-<UUID>.json` einer früheren Fassung.
    private static func isLegacyName(_ name: String) -> Bool {
        legacyFilePrefixes.contains { sourceID(fromFileName: name, prefix: $0) != nil }
    }
}
