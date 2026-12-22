import Foundation

/// Die Ablage der übertragenen Playlists — als Protokoll, damit Tests sie in einem
/// Temp-Verzeichnis betreiben und Fehler gezielt einstreuen können.
///
/// Muster und Begründung wie bei `DownloadFileStoring`: Alles Dateisystem hinter einer Naht, sonst
/// kann kein Test je einen Lösch- oder Ablagefehler nachstellen.
public protocol PlaylistStaging: Sendable {
    /// Übernimmt die vom System gemeldete Datei. **Synchron**, weil die Systemdatei nur bis zur
    /// Rückkehr aus dem Rückruf existiert — dieselbe Apple-Zusage wie beim Download.
    func stage(from temporaryURL: URL, sourceID: UUID, playlistDigest: String) throws

    /// Die abgelegte Datei dieser Quelle, **wenn sie noch gilt**: passender Abdruck und innerhalb
    /// der Frist. Sonst `nil` — und die nicht mehr gültige Datei ist dabei bereits entfernt.
    func usableFileURL(sourceID: UUID, playlistDigest: String, now: Date) -> URL?

    /// Entfernt die abgelegte Datei dieser Quelle. Kein Fehler, wenn es keine gibt.
    func remove(sourceID: UUID) throws

    /// Räumt alles weg, was keiner lebenden Quelle mehr zusteht oder nicht mehr gilt.
    func sweep(keeping sourceIDs: Set<UUID>, now: Date) throws

    /// Räumt nur, was **zeitlich** nicht mehr gilt — ohne Urteil darüber, welche Quellen es noch
    /// gibt.
    ///
    /// Getrennt von `sweep(keeping:now:)`, weil die beiden verschiedenes Wissen brauchen: Wer
    /// verwaiste Dateien erkennen will, muss die lebenden Quellen kennen, und die liegen in
    /// SwiftData. Der Übertragungsdienst kennt sie nicht und soll sie nicht kennen — er kann aber
    /// gefahrlos wegräumen, was ohnehin niemand mehr verwenden dürfte.
    func sweepExpired(now: Date) throws

    /// Räumt die gesamte Ablage — für das Zurücksetzen (B-728/B-738).
    func removeAll() throws

    /// Die Quellen, zu denen eine **noch gültige** Datei bereitliegt.
    ///
    /// Bewusst ohne Abdruck: Der Aufrufer der Wiederaufnahme kennt die Adresse nicht — sie liegt
    /// in der Keychain und wird erst im Import gelöst. Er fragt deshalb nur, für wen sich ein
    /// Anlauf überhaupt lohnt; ob die Datei dann wirklich passt, entscheidet der Import selbst
    /// über den Abdruck. Passt sie nicht, wird regulär geladen — die Ablage ist ein Zwischenlager,
    /// keine Zusage.
    func stagedSourceIDs(now: Date) -> Set<UUID>
}

/// Was beim Ablegen schiefgehen kann. Bewusst ohne Ursachentext: Der Aufrufer entscheidet, was er
/// dem Nutzer sagt; hier steht nur, **dass** die Ablage nicht ging.
public struct PlaylistStagingError: Error, Sendable, Equatable {
    public init() {}
}

/// Dateiablage unter einem eigenen Wurzelverzeichnis, ein Ordner: `Staging`.
///
/// **Nie im Backup** (`isExcludedFromBackupKey`): Eine Playlist ist gerätelokal, jederzeit neu
/// beschaffbar und bei großen Anbietern zweistellig megabytegroß.
///
/// **Der Dateiname trägt nie die Adresse** (ADR 0002). Er besteht aus der Quellen-Kennung und dem
/// **Abdruck** der Adresse — `<uuid>-<digest>`. Der Abdruck ist derselbe, den der Katalog seit
/// B-708 ohnehin speichert; er beantwortet die einzige Frage, die hier zählt: Gehört diese Datei
/// noch zu der Playlist, auf die die Quelle heute zeigt?
public struct PlaylistStagingStore: PlaylistStaging {
    private let root: URL

    /// Injiziert wird das Wurzelverzeichnis, nicht der `FileManager` — der ist nicht `Sendable`,
    /// und die hier genutzten Operationen sind ohnehin threadsicher. Muster wie
    /// `DownloadFileStore`.
    private var fileManager: FileManager { .default }

    public init(root: URL) {
        self.root = root
    }

    private var stagingDirectory: URL {
        root.appending(path: "Staging", directoryHint: .isDirectory)
    }

    /// **Die einzige erlaubte Existenzprüfung dieser Ablage.**
    ///
    /// `URL.path()` liefert den Pfad prozentkodiert — die Form für Adressen, nicht für das
    /// Dateisystem. Auf dem Gerät liegt die Ablage unter „Application Support"; aus dem Leerzeichen
    /// würde `%20`, und `fileExists` verneinte einen Pfad, den es so nie gab. Genau daran gingen
    /// unter B-652 am Gerät alle fertigen Downloads verloren, während jeder Test grün blieb — die
    /// Tests liefen unter `NSTemporaryDirectory()`, wo nichts kodiert werden muss. Deshalb hier
    /// dieselbe Konsequenz: eine Stelle, nicht überall verstreut.
    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Der Name ist die ganze Zuordnung: Quelle **und** Playlist-Abdruck.
    private static func fileName(sourceID: UUID, playlistDigest: String) -> String {
        "\(sourceID.uuidString)-\(playlistDigest)"
    }

    /// Aus einem Dateinamen zurück auf die Quelle. `nil` für alles, was nicht diesem Muster folgt
    /// — solche Dateien gehören niemandem und werden beim Räumen entfernt.
    private static func sourceID(fromFileName name: String) -> UUID? {
        // Die UUID-Textform ist mit 36 Zeichen fest; danach muss ein Trenner folgen. Bewusst nicht
        // über `split(separator: "-")`: Die UUID enthält selbst Bindestriche.
        guard name.count > 37 else { return nil }
        let grenze = name.index(name.startIndex, offsetBy: 36)
        guard name[grenze] == "-" else { return nil }
        return UUID(uuidString: String(name[name.startIndex..<grenze]))
    }

    private func fileURL(sourceID: UUID, playlistDigest: String) -> URL {
        stagingDirectory.appending(path: Self.fileName(sourceID: sourceID, playlistDigest: playlistDigest))
    }

    private func prepareDirectory() throws {
        if !exists(stagingDirectory) {
            try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        }
        try excludeFromBackup(stagingDirectory)
    }

    /// Der Backup-Ausschluss wird bei **jeder** Vorbereitung geprüft, nicht nur beim Anlegen.
    ///
    /// Sonst gäbe es zwei Wege, ihn dauerhaft zu verlieren: einen Abbruch zwischen Anlegen und
    /// Markieren, und ein einmal fehlgeschlagenes Setzen. Beide Male bekäme das Verzeichnis die
    /// Markierung nie wieder, ohne dass irgendetwas auffällig wäre. Begründung übernommen von
    /// `DownloadFileStore` — dort steht dieselbe Falle.
    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    // MARK: - Übernehmen

    public func stage(from temporaryURL: URL, sourceID: UUID, playlistDigest: String) throws {
        do {
            try prepareDirectory()
            // Erst die alten Stände DIESER Quelle weg, dann die neue Datei hin. Ohne diesen Schritt
            // bliebe nach einem Adresswechsel die Datei des alten Abdrucks liegen und belegte
            // Platz, den niemand mehr abräumt — sie gehört zu keiner gültigen Playlist mehr.
            try removeFiles(ofSource: sourceID)
            let destination = fileURL(sourceID: sourceID, playlistDigest: playlistDigest)
            // Ersetzen statt verschieben-nach-löschen: Zwei Fenster derselben Quelle (iPad) können
            // gleichzeitig fertig werden. „Letzter gewinnt" ist richtig — eine halb überschriebene
            // Datei wäre es nicht.
            if exists(destination) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: destination)
            }
        } catch {
            throw PlaylistStagingError()
        }
    }

    // MARK: - Lesen

    public func usableFileURL(sourceID: UUID, playlistDigest: String, now: Date) -> URL? {
        let candidate = fileURL(sourceID: sourceID, playlistDigest: playlistDigest)
        guard exists(candidate) else {
            // Ein anderer Abdruck derselben Quelle wäre eine Datei zu einer Playlist, auf die die
            // Quelle nicht mehr zeigt. Sie hier zu räumen ist billiger als ein Sweep, der sie erst
            // beim nächsten Start fände.
            try? removeFiles(ofSource: sourceID)
            return nil
        }
        guard PlaylistTransferAssessment.isStagedFileFresh(age: age(of: candidate, now: now)) else {
            try? fileManager.removeItem(at: candidate)
            return nil
        }
        return candidate
    }

    /// `nil`, wenn sich das Alter nicht bestimmen lässt. Ob ein Alter noch gilt, entscheidet
    /// ausschließlich `PlaylistTransferAssessment.isStagedFileFresh` — die Begründung der Regel
    /// steht dort und soll nicht an zwei Orten gepflegt werden müssen. Ein negatives Alter ist
    /// dabei ein realer Fall, kein theoretischer: eine zurückgestellte Uhr genügt.
    private func age(of url: URL, now: Date) -> TimeInterval? {
        guard let werte = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let geändert = werte.contentModificationDate else { return nil }
        return now.timeIntervalSince(geändert)
    }

    // MARK: - Räumen

    public func remove(sourceID: UUID) throws {
        do {
            try removeFiles(ofSource: sourceID)
        } catch {
            throw PlaylistStagingError()
        }
    }

    /// Entfernt **alle** Dateien dieser Quelle, unabhängig vom Abdruck.
    private func removeFiles(ofSource sourceID: UUID) throws {
        for datei in try inhalt() where Self.sourceID(fromFileName: datei.lastPathComponent) == sourceID {
            try fileManager.removeItem(at: datei)
        }
    }

    public func sweep(keeping sourceIDs: Set<UUID>, now: Date) throws {
        try sweep(now: now) { quelle in sourceIDs.contains(quelle) }
    }

    public func sweepExpired(now: Date) throws {
        try sweep(now: now) { _ in true }
    }

    /// Der gemeinsame Rumpf beider Räumungen. `gehörtDazu` entscheidet über die Quelle, die
    /// Frischeregel über die Zeit — und die kommt in **beiden** Fällen aus derselben Funktion wie
    /// beim Abruf. Zwei getrennte Zeitregeln wären zwei Orte, an denen dieselbe Antwort
    /// auseinanderlaufen kann; genau daran ist die Frist schon einmal gescheitert.
    private func sweep(now: Date, gehörtDazu: (UUID) -> Bool) throws {
        do {
            for datei in try inhalt() {
                guard let quelle = Self.sourceID(fromFileName: datei.lastPathComponent) else {
                    // Kein gültiger Name — gehört niemandem und kann niemandem fehlen.
                    try fileManager.removeItem(at: datei)
                    continue
                }
                let gilt = PlaylistTransferAssessment.isStagedFileFresh(age: age(of: datei, now: now))
                if !gehörtDazu(quelle) || !gilt {
                    try fileManager.removeItem(at: datei)
                }
            }
        } catch {
            throw PlaylistStagingError()
        }
    }

    public func removeAll() throws {
        do {
            guard exists(stagingDirectory) else { return }
            try fileManager.removeItem(at: stagingDirectory)
        } catch {
            throw PlaylistStagingError()
        }
    }

    public func stagedSourceIDs(now: Date) -> Set<UUID> {
        guard let dateien = try? inhalt() else { return [] }
        var quellen: Set<UUID> = []
        for datei in dateien {
            guard let quelle = Self.sourceID(fromFileName: datei.lastPathComponent),
                  PlaylistTransferAssessment.isStagedFileFresh(age: age(of: datei, now: now)) else {
                continue
            }
            quellen.insert(quelle)
        }
        return quellen
    }

    /// Der Verzeichnisinhalt — leer, solange es das Verzeichnis noch nicht gibt. Ein fehlendes
    /// Verzeichnis ist kein Fehler, sondern der Normalzustand vor der ersten Übertragung.
    private func inhalt() throws -> [URL] {
        guard exists(stagingDirectory) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: stagingDirectory, includingPropertiesForKeys: nil
        )
    }
}
