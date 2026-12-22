import CoreGraphics
import Foundation
import ImageIO
import IPTVModels
import UniformTypeIdentifiers

/// Das Vorschaubild eines Downloads, auf dem Gerät (B-677 Teil B).
///
/// **Warum es das überhaupt gibt:** Die Downloads-Liste holt ihre Plakate aus dem Netz und hält
/// sie nur im Arbeitsspeicher. Nach einem App-Neustart im Flugmodus zeigte sie deshalb lauter
/// Platzhalter — ausgerechnet dort, wo Offline-Titel hingehören. Ein Titel, der auf dem Gerät
/// liegt, sollte sein Bild dabeihaben.
///
/// **Und warum es NEBEN der Download-Buchführung steht, nicht in ihr.** Naheliegend wäre gewesen,
/// das Bild als weiteres Download-Artefakt zu führen. Das wäre falsch: Die Artefakt-Tabelle ist
/// nach *Zuständen* geschlüsselt, und Löschpflichten entstehen dort als Differenz zweier Zustände.
/// Die Lebensdauer dieses Bildes ist aber die der **Zeile**, nicht die eines Zustands — das
/// Löschen einer Zeile ist gar kein Zustandsübergang. Die Tabelle hätte also nie eine Löschpflicht
/// ergeben, während jede ihrer elf Zeilen hätte angefasst werden müssen. Genau diese Ecke hat in
/// diesem Projekt die meisten Nacharbeiten gekostet; sie wird hier nicht erweitert.
///
/// **Der Schlüssel ist die Zeilen-Kennung, nicht der Titel.** Zwei Downloads desselben Films sind
/// zwei Zeilen und bekommen zwei Dateien. Über den Titel geteilt, ließe das Löschen der einen
/// Zeile die andere ohne Bild zurück.
///
/// **Aufräumen ist Ergebnis, keine Erinnerungsleistung:** Neben dem Löschen an der Absicht gibt es
/// `sweep(keepingRowIDs:)`. Ein Absturz zwischen dem Entfernen der Zeile und dem Löschen der Datei
/// hinterließe sonst für immer eine Waise.
public actor DownloadArtworkStore {
    /// Längere Kante des gespeicherten Bildes. 600 px decken 200 pt bei dreifacher Auflösung —
    /// deutlich mehr als die Zeilenhöhe der Downloads-Liste braucht, und immer noch eine Datei in
    /// der Größenordnung einiger Dutzend Kilobyte. Für ein Bild neben einem Film von einem
    /// Gigabyte ist das keine erwähnenswerte Größe.
    static let maxPixelSize = 600
    private static let compressionQuality = 0.75

    private let root: URL
    private let loadBytes: @Sendable (URL) async -> Data?
    private var fileManager: FileManager { .default }

    /// `root` ist dieselbe Wurzel, unter der auch `Staging` und `Files` liegen — die Bilder werden
    /// deren Geschwister. In Tests ein Temp-Verzeichnis.
    ///
    /// Der Ladeweg ist injizierbar, damit Tests die Ablage ohne Netz betreiben können — dieselbe
    /// Naht wie bei der Dateiablage der Downloads. Ohne sie wäre der interessanteste Fall, das
    /// gleichzeitige Schreiben derselben Zeile, gar nicht prüfbar.
    public init(
        root: URL,
        loadBytes: @escaping @Sendable (URL) async -> Data? = { url in
            try? await URLSession.shared.data(from: url).0
        }
    ) {
        self.root = root
        self.loadBytes = loadBytes
    }

    private var directory: URL { root.appending(path: "Artwork", directoryHint: .isDirectory) }

    /// Der Dateiname ist die Kennung selbst. Ein Ausbruch aus dem Verzeichnis ist damit
    /// strukturell ausgeschlossen — eine UUID kann keine Schrägstriche und kein `..` enthalten.
    private func fileURL(_ rowID: UUID) -> URL {
        directory.appending(path: "\(rowID.uuidString).jpg")
    }

    /// Prozentkodierte Pfade verneinen Verzeichnisse, die es gibt (B-652: „Application Support"
    /// enthält ein Leerzeichen). Deshalb überall dieselbe Prüfung.
    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Die Adresse des lokalen Bildes, falls es eines gibt.
    public func imageURL(rowID: UUID) -> URL? {
        let url = fileURL(rowID)
        return exists(url) ? url : nil
    }

    /// Holt und speichert das Bild — **nur, wenn noch keines da ist.**
    ///
    /// Derselbe Aufruf dient zwei Anlässen: dem Einreihen eines Downloads und der Heilung, wenn
    /// die Liste eine Zeile ohne Datei zeigt. Beide wollen dasselbe, also gibt es dafür auch nur
    /// einen Weg.
    ///
    /// **Ein Fehlschlag bleibt folgenlos und wiederholbar.** Es wird nichts vermerkt, kein
    /// Fehlerzustand gesetzt, nichts gesperrt: Der nächste Aufbau der Zeile versucht es einfach
    /// erneut. Ein gemerkter Fehlschlag würde die Heilung gegen sich selbst sperren.
    ///
    /// **Zum Rennen:** Zwei gleichzeitige Aufrufe für dieselbe Zeile können beide an der
    /// Existenzprüfung hier vorbei — das `await` unterbricht den Aktor. Der Preis ist ein
    /// doppelter Ladevorgang, und der ist verschmerzbar. **Die eigentliche Garantie liegt nicht
    /// hier, sondern in `writeAtomically`** (B-696): Diese Prüfung ist nur die billige Abkürzung,
    /// die den Ladevorgang im Normalfall erspart.
    public func storeIfMissing(
        rowID: UUID,
        from remoteURL: URL,
        isStillAllowed: @escaping @Sendable () -> Bool = { true }
    ) async {
        // B-954: Freigabe und Abbruch unmittelbar vor Transport und Dateischreibung prüfen.
        // So startet nach einem Sperrwechsel weder ein neuer Abruf noch landet eine verspätete
        // Antwort als lokale Datei auf dem Gerät.
        guard !Task.isCancelled, isStillAllowed() else { return }
        guard imageURL(rowID: rowID) == nil else { return }
        // Für die Adresse eines Anbieterlogos ist das eine echte Anfrage; für ein TMDB-Plakat
        // meist keine, weil dieselbe Adresse beim Anzeigen der Detailseite bereits durch den
        // HTTP-Zwischenspeicher gelaufen ist. Genau einmal je Zeile, danach nie wieder.
        guard let data = await loadBytes(remoteURL) else { return }
        guard !Task.isCancelled, isStillAllowed() else { return }
        guard let encoded = Self.encodeJPEG(from: data) else { return }
        guard !Task.isCancelled, isStillAllowed() else { return }
        try? writeAtomically(encoded, rowID: rowID)
    }

    /// Löscht das Bild dieser Zeile. Kein Fehler nach außen — es gibt nichts, was der Aufrufer
    /// anders machen könnte, und der Kehraus fängt, was hier misslingt.
    public func remove(rowID: UUID) {
        try? fileManager.removeItem(at: fileURL(rowID))
    }

    /// Entfernt jedes Bild, zu dem es keine Zeile mehr gibt.
    ///
    /// **Die Schonliste muss aus einem erfolgreichen Lesen stammen.** Wird sie aus einem
    /// fehlgeschlagenen Lesen gebildet, ist sie leer — und dieser Aufruf löschte dann sämtliche
    /// Bilder. Der Aufrufer trägt diese Verantwortung; hier ist sie nur benannt.
    public func sweep(keepingRowIDs: Set<UUID>) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        let keptNames = Set(keepingRowIDs.map { "\($0.uuidString).jpg" })
        for entry in entries where !keptNames.contains(entry.lastPathComponent) {
            try? fileManager.removeItem(at: entry)
        }
    }

    // MARK: - Innenleben

    /// Verkleinern und als JPEG kodieren — über ImageIO, wie alles Bildhafte in diesem Projekt
    /// (die Regel „kein UIKit" gilt auch hier). `nonisolated static`, damit die Rechenarbeit den
    /// Aktor nicht besetzt.
    private nonisolated static func encodeJPEG(from data: Data) -> Data? {
        guard let decoded = decodePosterImage(data: data, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let target = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            target, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, decoded.cgImage, [
            kCGImageDestinationLossyCompressionQuality: compressionQuality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return target as Data
    }

    /// Erst daneben schreiben, dann an seinen Platz rücken. Ein Abbruch mitten im Schreiben
    /// hinterlässt damit höchstens eine temporäre Datei, nie ein halbes Bild unter dem Namen, den
    /// die Anzeige liest.
    ///
    /// **Die erste Schreibung gewinnt — für immer, gegen jeden Aufrufer** (B-696). Existiert die
    /// Zieldatei bereits, wird die frisch geladene verworfen statt sie zu ersetzen.
    ///
    /// **Warum die Prüfung HIER steht und nicht (nur) am Eingang:** Zwischen der Prüfung in
    /// `storeIfMissing` und dieser Stelle liegt das Laden der Bilddaten, und das gibt den Aktor
    /// frei. In dieser Zeit kann ein anderer Weg das Bild längst abgelegt haben. Solange beide
    /// Wege dieselbe Adresse luden, war das Ersetzen folgenlos — seit ein Bild auch von der
    /// Serienseite nachgetragen werden darf, können zwei Wege VERSCHIEDENE Bilder bringen, und
    /// dann wäre es kein Nachtragen mehr, sondern ein Austausch.
    ///
    /// Zwischen `exists` und `moveItem` liegt kein `await`; auf dem Aktor kann sich also nichts
    /// dazwischenschieben. Ein fremder Prozess könnte es — den gibt es für dieses Verzeichnis
    /// nicht, und gegen ihn hülfe auch keine Prüfung an der Aufrufstelle.
    private func writeAtomically(_ data: Data, rowID: UUID) throws {
        // Still: dasselbe Tor wie `PosterDiskStore`. Ein Bild, das nach `deleteFiles`
        // wieder landet, überlebt den Reset — das Nachfegen räumt keine Dateien.
        guard ActivityQuiesce.current.mayStart() else { return }
        try prepareDirectory()
        let temporaryURL = directory.appending(path: "\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporaryURL, options: .atomic)
            let destination = fileURL(rowID)
            guard !exists(destination) else {
                try? fileManager.removeItem(at: temporaryURL)
                return
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    /// Der Backup-Ausschluss wird bei **jeder** Vorbereitung geprüft, nicht nur beim Anlegen —
    /// dieselbe Begründung wie bei den Mediendateien: Ein Abbruch zwischen Anlegen und Markieren
    /// oder ein einmal fehlgeschlagenes Setzen nähme dem Verzeichnis die Markierung sonst dauerhaft.
    /// Diese Bilder sind wiederbeschaffbar und gehören in kein iCloud-Backup.
    private func prepareDirectory() throws {
        if !exists(directory) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var mutable = directory
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }
}
