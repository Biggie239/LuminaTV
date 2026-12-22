import Foundation

/// Ablage der MetricKit-Diagnoseberichte — plattformneutral und ohne MetricKit-Abhängigkeit
/// (B-769). `MetricKitDiagnosticsSubscriber` (`Apple/Shared`, nur iOS) liefert ausschließlich die
/// rohen JSON-Bytes einer Payload; alles Weitere — Ablegen, Deckeln, Zählen, Exportieren — sitzt
/// hier, damit Paket-Tests es ohne echtes MetricKit und ohne eine echte App-Instanz prüfen können.
/// Muster wie `PlaylistStagingStore`: das Wurzelverzeichnis wird injiziert, nicht `FileManager`.
public protocol DiagnosticReportStoring: Sendable {
    /// Legt einen neuen Bericht ab und deckelt danach auf `DiagnosticReportStore.capacity`
    /// Dateien — die ältesten fliegen zuerst.
    func store(_ data: Data, now: Date) throws
    /// Anzahl der zurzeit abgelegten Berichte.
    func count() -> Int
    /// Zeitpunkt des jüngsten Berichts, `nil` wenn die Ablage leer ist.
    func latestReportDate() -> Date?
    /// Alle abgelegten Berichte, älteste zuerst.
    func allReportURLs() -> [URL]
    /// Räumt die gesamte Ablage — Teil des App-Resets (B-728), eingehängt in
    /// `AppResetController.buildEngine` über die generische `DirectoryTreeReset`-Wurzelliste.
    func removeAll() throws
}

public extension DiagnosticReportStoring {
    func store(_ data: Data) throws { try store(data, now: Date()) }
}

/// Was beim Ablegen oder Exportieren schiefgehen kann. Bewusst ohne Ursachentext, wie
/// `PlaylistStagingError` — der Aufrufer entscheidet, was er dem Nutzer zeigt.
public struct DiagnosticReportStoreError: Error, Sendable, Equatable {
    public init() {}
}

/// Dateiablage unter einem eigenen Wurzelverzeichnis. In Produktion
/// `Application Support/de.lokalwerk.iptv.diagnostics` (`productionDirectoryURL`).
///
/// **Der Dateiname trägt den Zeitstempel, sonst nichts.** `<yyyyMMdd'T'HHmmssSSS>-<8 Hex>.json` —
/// der feste, gebietsschema-freie Zeitstempel-Anteil steht bewusst links, damit die
/// lexikografische Sortierung des Dateisystems bereits die chronologische ist; kein Lese- oder
/// Export-Pfad muss dafür `contentModificationDate` befragen. Der Hex-Anhang verhindert nur
/// Kollisionen, wenn `didReceive` mehrere Payloads in derselben Millisekunde liefert.
public struct DiagnosticReportStore: DiagnosticReportStoring {
    public static let directoryName = "de.lokalwerk.iptv.diagnostics"
    /// B-769, Plan-Vorgabe: 20 Berichte. MetricKit liefert höchstens einmal täglich (Apple-Doku
    /// an `MXMetricManagerSubscriber`) — das deckt komfortabel mehrere Wochen ab, ohne
    /// unbegrenzt zu wachsen.
    public static let capacity = 20

    private let root: URL
    private var fileManager: FileManager { .default }

    public init(root: URL) {
        self.root = root
    }

    /// Application Support ist praktisch immer auflösbar; scheitert es dennoch, ist das ein
    /// Plattformfehler, den der Aufrufer sehen soll — dieselbe Haltung wie
    /// `FileAppResetStateStore.productionFileURL`, statt still in ein löschbares
    /// Temp-Verzeichnis auszuweichen.
    public static func productionDirectoryURL(fileManager: FileManager = .default) throws -> URL {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            throw DiagnosticReportStoreError()
        }
        return support.appending(path: directoryName, directoryHint: .isDirectory)
    }

    /// Fester Formatierer (`en_US_POSIX`, UTC) — wie `ImportMapping.textualModifiedDateFormatter`:
    /// die Gebietsschema-freie Form ist Pflicht, sonst hinge die Dateinamens-Sortierung an den
    /// Geräteeinstellungen.
    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS"
        return formatter
    }()

    /// Länge des Zeitstempel-Anteils im Dateinamen (`yyyyMMdd'T'HHmmssSSS` = 8+1+9 Zeichen).
    private static let timestampLength = 18

    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func prepareDirectory() throws {
        if !exists(root) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        try excludeFromBackup(root)
    }

    /// Wie `PlaylistStagingStore.excludeFromBackup` — bei JEDER Vorbereitung geprüft, nicht nur
    /// beim Anlegen, sonst gäbe es zwei Wege, die Markierung dauerhaft zu verlieren (ein Abbruch
    /// zwischen Anlegen und Markieren, ein einmal fehlgeschlagenes Setzen).
    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    private static func fileName(for date: Date) -> String {
        let timestamp = filenameDateFormatter.string(from: date)
        let suffix = UUID().uuidString.prefix(8)
        return "\(timestamp)-\(suffix).json"
    }

    private static func date(fromFileName name: String) -> Date? {
        guard name.count > timestampLength else { return nil }
        let timestamp = String(name.prefix(timestampLength))
        return filenameDateFormatter.date(from: timestamp)
    }

    public func store(_ data: Data, now: Date = Date()) throws {
        do {
            try prepareDirectory()
            let destination = root.appending(path: Self.fileName(for: now))
            try data.write(to: destination, options: .atomic)
            try evictOldest()
        } catch {
            throw DiagnosticReportStoreError()
        }
    }

    public func count() -> Int {
        sortedReportURLs().count
    }

    public func latestReportDate() -> Date? {
        guard let newest = sortedReportURLs().last else { return nil }
        return Self.date(fromFileName: newest.lastPathComponent)
    }

    public func allReportURLs() -> [URL] {
        sortedReportURLs()
    }

    public func removeAll() throws {
        do {
            guard exists(root) else { return }
            try fileManager.removeItem(at: root)
        } catch {
            throw DiagnosticReportStoreError()
        }
    }

    /// Deckel nach jedem Schreiben: alles jenseits von `capacity`, älteste zuerst, fliegt.
    /// Einzelne Löschfehler werden verschluckt (`try?`) — ein Bericht, der sich nicht entfernen
    /// lässt, darf das Schreiben des neuen nicht rückgängig machen; der nächste Schreibvorgang
    /// versucht es erneut.
    private func evictOldest() throws {
        let all = sortedReportURLs()
        guard all.count > Self.capacity else { return }
        for url in all.prefix(all.count - Self.capacity) {
            try? fileManager.removeItem(at: url)
        }
    }

    /// Älteste zuerst — die Namensbildung macht die lexikografische Sortierung bereits
    /// chronologisch (siehe Typ-Kommentar), eine Dateisystem-Zeitstempel-Abfrage ist unnötig.
    private func sortedReportURLs() -> [URL] {
        guard exists(root) else { return [] }
        guard let inhalt = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return inhalt.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

extension DiagnosticReportStore {
    /// Baut ein Zip aus allen abgelegten Berichten, für den `ShareLink`-Export (B-769, iOS).
    ///
    /// **`NSFileCoordinator` statt eigenem Zip-Code.** Liest man ein Verzeichnis mit der Absicht
    /// `.forUploading`, liefert das System selbst ein temporäres Zip dieses Verzeichnisses —
    /// dieselbe Maschinerie, die hinter „Ordner sichern" in Dateien-Apps steht. Keine neue
    /// Abhängigkeit, kein selbstgeschriebenes Zip-Format.
    ///
    /// Die vom Koordinator gelieferte Datei lebt nur bis zum Ende des Zugriffs-Blocks — sie wird
    /// deshalb sofort nach `destinationDirectory` kopiert, bevor der Block zurückkehrt.
    public func exportZipURL(destinationDirectory: URL) throws -> URL {
        guard exists(root) else { throw DiagnosticReportStoreError() }
        let destination = destinationDirectory.appending(path: "LuminaTV-Diagnose.zip")
        var coordinatorError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: root, options: [.forUploading], error: &coordinatorError) { zippedURL in
            do {
                if exists(destination) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: zippedURL, to: destination)
            } catch {
                copyError = error
            }
        }
        guard coordinatorError == nil, copyError == nil else {
            throw DiagnosticReportStoreError()
        }
        return destination
    }
}
