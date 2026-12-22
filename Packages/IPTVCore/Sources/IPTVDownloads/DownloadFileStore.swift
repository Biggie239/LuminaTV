import Foundation
import IPTVModels

/// Die Ablage der Download-Dateien — als Protokoll, damit Tests sie in einem Temp-Verzeichnis
/// betreiben und Fehler gezielt einstreuen können.
///
/// Alles Dateisystem des Downloads liegt hinter dieser Naht. Im Vorgängerentwurf war es über den
/// Transferdienst verteilt, weshalb kein Test je einen Löschfehler nachstellen konnte.
public protocol DownloadFileStoring: Sendable {
    /// Übernimmt die vom System gemeldete Datei unter den Namen des Versuchs. **Synchron**, weil
    /// die Systemdatei nur bis zur Rückkehr aus dem Rückruf existiert.
    func stage(from temporaryURL: URL, attemptID: UUID) throws

    /// Prüft die übernommene Datei und legt sie unter ihrem Endnamen ab.
    func promote(attemptID: UUID, to relativeFilePath: String, expectedByteCount: Int64?) throws -> Int64

    func stagedFileExists(attemptID: UUID) -> Bool
    func storedFileExists(relativeFilePath: String) -> Bool
    func storedFileURL(relativeFilePath: String) -> URL?
    func storedByteCount(relativeFilePath: String) -> Int64

    func removeStagedFile(attemptID: UUID) throws
    func removeStoredFile(relativeFilePath: String) throws

    /// Räumt alles weg, was keiner Zeile mehr zusteht.
    func sweep(keepingStagedAttempts: Set<UUID>, storedFileNames: Set<String>) throws
}

/// Was beim Ablegen schiefgehen kann — mit dem Grund, der an der Zeile landet.
public struct DownloadFileStoreError: Error, Sendable, Equatable {
    public let reason: DownloadFailureReason
    public init(reason: DownloadFailureReason) { self.reason = reason }
}

/// Dateiablage unter dem app-eigenen Verzeichnis. Zwei Ordner: `Staging` für laufende Versuche,
/// `Files` für fertige Downloads.
///
/// **Nie im Backup** (`isExcludedFromBackupKey`): Diese Dateien sind gerätelokal und
/// wiederbeschaffbar; ein Backup mit mehreren Gigabyte Filmen wäre eine Zumutung.
public struct DownloadFileStore: DownloadFileStoring {
    private let root: URL

    /// Injiziert wird das Wurzelverzeichnis, nicht der `FileManager`: Der ist nicht `Sendable`,
    /// und seine hier genutzten Operationen sind ohnehin threadsicher. Die Testbarkeit hängt am
    /// Verzeichnis, nicht am Manager.
    private var fileManager: FileManager { .default }

    /// `root` ist die Wurzel der beiden Ordner. In der App das Application-Support-Verzeichnis,
    /// in Tests ein Temp-Verzeichnis.
    public init(root: URL) {
        self.root = root
    }

    private var stagingDirectory: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
    private var filesDirectory: URL { root.appending(path: "Files", directoryHint: .isDirectory) }

    private func stagedURL(_ attemptID: UUID) -> URL {
        stagingDirectory.appending(path: attemptID.uuidString)
    }

    /// Endnamen dürfen nie in ein anderes Verzeichnis zeigen — ein Anbieter-Dateiname mit
    /// Schrägstrichen oder `..` wäre sonst ein Weg aus der Ablage heraus.
    private func storedURL(_ relativeFilePath: String) -> URL? {
        guard !relativeFilePath.isEmpty,
              relativeFilePath == URL(filePath: relativeFilePath).lastPathComponent,
              relativeFilePath != ".", relativeFilePath != ".." else { return nil }
        return filesDirectory.appending(path: relativeFilePath)
    }

    /// **Die einzige erlaubte Existenzprüfung dieser Ablage (B-652).**
    ///
    /// `URL.path()` liefert den Pfad prozentkodiert — die Form für Adressen, nicht für das
    /// Dateisystem. Auf dem Gerät liegt die Ablage unter „Application Support"; aus dem Leerzeichen
    /// wird `%20`, und `fileExists` verneint einen Pfad, den es so nie gab. **Am Gerät ging dadurch
    /// jeder fertige Download verloren**: Das Bereitlegen gelang, das anschließende Übernehmen fand
    /// die Datei nicht und meldete „Übertragung unterbrochen".
    ///
    /// Warum es niemandem auffiel: Beim Bereitlegen ist dasselbe falsche „nein" folgenlos (es
    /// überspringt nur das Aufräumen einer Altdatei, und `moveItem` arbeitet auf der URL), und alle
    /// Tests liefen unter `NSTemporaryDirectory()`, wo kein Zeichen kodiert werden muss.
    ///
    /// Die Prüfung liegt deshalb an **einer** Stelle statt neunmal verstreut: Ein wiederkehrender
    /// `\.path()`-Aufruf wäre sonst jederzeit wieder eingebaut, ohne dass ein Test es merkt.
    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func prepareDirectories() throws {
        for directory in [stagingDirectory, filesDirectory] {
            if !exists(directory) {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try excludeFromBackup(directory)
        }
    }

    /// Der Backup-Ausschluss wird bei **jeder** Vorbereitung geprüft, nicht nur beim Anlegen.
    ///
    /// Sonst gäbe es zwei Wege, ihn dauerhaft zu verlieren: einen Abbruch zwischen Anlegen und
    /// Markieren, und ein einmal fehlgeschlagenes Setzen. Beide Male bekäme das Verzeichnis die
    /// Markierung nie wieder, und jeder später abgelegte Film liefe ins Backup — ohne dass
    /// irgendetwas auffällig wäre.
    ///
    /// Scheitert das Setzen, scheitert die Ablage: Die Markierung ist eine Vorbedingung dieser
    /// Ablage, keine Verschönerung. Mehrere Gigabyte Filme in einem iCloud-Backup wären für den
    /// Nutzer teurer als ein Download, der sich ehrlich beschwert.
    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    // MARK: - Übernehmen und ablegen

    public func stage(from temporaryURL: URL, attemptID: UUID) throws {
        do {
            try prepareDirectories()
            let destination = stagedURL(attemptID)
            if exists(destination) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
        } catch {
            throw DownloadFileStoreError(reason: .storageUnavailable)
        }
    }

    public func promote(
        attemptID: UUID, to relativeFilePath: String, expectedByteCount: Int64?
    ) throws -> Int64 {
        // Der Name muss zu DIESEM Versuch gehören. Ohne diese Prüfung könnte eine Zeile den Platz
        // einer fremden Enddatei beanspruchen und sie beim Verschieben überschreiben — zwei Zeilen
        // zeigten danach auf dieselben Bytes, und ein Film wäre stillschweigend ein anderer.
        guard DownloadFileName.belongs(relativeFilePath, to: attemptID),
              let destination = storedURL(relativeFilePath) else {
            throw DownloadFileStoreError(reason: .storageUnavailable)
        }
        let source = stagedURL(attemptID)
        guard exists(source) else {
            // Absturz zwischen dem Verschieben und dem Vermerk: Liegt die Enddatei schon da, war
            // das Verschieben erfolgreich. Der Name beweist, dass sie zu genau diesem Versuch
            // gehört, und ihre Prüfungen hat sie vor dem Verschieben bestanden.
            let alreadyPromoted = byteCount(at: destination)
            guard alreadyPromoted > 0 else {
                throw DownloadFileStoreError(reason: .transferInterrupted)
            }
            return alreadyPromoted
        }
        // Die Größe kommt von der PLATTE, nicht vom Zähler der Sitzung:
        // Genau diese Zahl wird gespeichert, und genau sie prüft der Abgleich später gegen
        // dieselbe Datei. Zwei Quellen könnten auseinanderlaufen.
        let actual = byteCount(at: source)
        if let reason = DownloadPolicy.rejectsSize(actual: actual, expected: expectedByteCount) {
            throw DownloadFileStoreError(reason: reason)
        }
        if let reason = DownloadPolicy.rejectsPrefix(prefix(of: source)) {
            throw DownloadFileStoreError(reason: reason)
        }
        do {
            try prepareDirectories()
            if exists(destination) {
                // Am Ziel kann nur eine eigene Restdatei liegen: Der Name trägt die
                // Versuchskennung, und fremde Namen sind oben abgewiesen worden.
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw DownloadFileStoreError(reason: .storageUnavailable)
        }
        return actual
    }

    // MARK: - Auskunft

    public func stagedFileExists(attemptID: UUID) -> Bool {
        exists(stagedURL(attemptID))
    }

    public func storedFileExists(relativeFilePath: String) -> Bool {
        guard let url = storedURL(relativeFilePath) else { return false }
        return exists(url)
    }

    public func storedFileURL(relativeFilePath: String) -> URL? {
        guard let url = storedURL(relativeFilePath),
              exists(url) else { return nil }
        return url
    }

    public func storedByteCount(relativeFilePath: String) -> Int64 {
        guard let url = storedURL(relativeFilePath) else { return 0 }
        return byteCount(at: url)
    }

    // MARK: - Entfernen

    public func removeStagedFile(attemptID: UUID) throws {
        try remove(at: stagedURL(attemptID))
    }

    public func removeStoredFile(relativeFilePath: String) throws {
        guard let url = storedURL(relativeFilePath) else { return }
        try remove(at: url)
    }

    /// Ein nicht vorhandener Bestand ist bereits das Ziel — kein Fehler.
    private func remove(at url: URL) throws {
        guard exists(url) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw DownloadFileStoreError(reason: .storageUnavailable)
        }
    }

    /// Räumt alles weg, was keiner Zeile mehr zusteht — die Heilung für jedes Absturzfenster
    /// zwischen einem Übergang und seiner Löschung.
    ///
    /// Behalten wird nach der **Artefakt-Regel der Zustände**, nicht nach Pfadfeldern: Genau
    /// deshalb braucht dieser Entwurf keinen eigenen „Löschen fehlgeschlagen"-Zustand. Ein
    /// misslungenes Löschen ist ein vorübergehendes Delta, kein dauerhaftes Leck.
    public func sweep(keepingStagedAttempts: Set<UUID>, storedFileNames: Set<String>) throws {
        let keptStagedNames = Set(keepingStagedAttempts.map(\.uuidString))
        try sweepDirectory(stagingDirectory, keeping: keptStagedNames)
        try sweepDirectory(filesDirectory, keeping: storedFileNames)
    }

    private func sweepDirectory(_ directory: URL, keeping names: Set<String>) throws {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries where !names.contains(entry.lastPathComponent) {
            try? fileManager.removeItem(at: entry)
        }
    }

    // MARK: - Messen

    private func byteCount(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize else { return 0 }
        return Int64(size)
    }

    /// Der Ausschnitt, an dem die Klassifikation entscheidet. Die Länge kommt von dort, nicht von
    /// hier — sonst liefe das Fenster der Prüfung von dem auseinander, was ihr gereicht wird.
    private func prefix(of url: URL) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: DownloadPolicy.headByteLimit)) ?? Data()
    }
}
