import CoreGraphics
import Foundation
import ImageIO
import IPTVModels
import UniformTypeIdentifiers

/// Die lokalen Bühnenbilder im geteilten Bereich — B-868 PR 1.
///
/// Die App lädt das Bild, verkleinert es und legt es als **neu kodiertes JPEG** unter einem
/// Namen ab, der nur aus der Quelladresse gehasht ist (`TopShelfImageFile`). Die Erweiterung
/// liest nur und braucht kein Netz. Nicht-Bilder scheitern beim Dekodieren und erzeugen keine
/// Datei; Metadaten der Quelle gehen bei der Re-Kodierung verloren.
///
/// **Die Kodierung ist bewusst eine kleine Dublette** zu `DownloadArtworkStore.encodeJPEG`:
/// Das liegt in `IPTVDesignSystem` (zieht SwiftUI), und die Erweiterung darf es nicht linken.
///
/// **Reset-Tor:** `ActivityQuiesce` liegt in `IPTVModels`, das dieses Modul ohnehin zieht — das
/// Tor wie bei `DownloadArtworkStore` ist also ohne neue Abhängigkeit erreichbar. Ein Bild, das
/// nach einem App-Reset noch landet, überlebt ihn sonst.
///
/// **Aufräumen ist Ergebnis, keine Erinnerungsleistung:** `sweep(keeping:)` hält das Verzeichnis
/// auf den referenzierten Dateien. Ein Leser mit einer älteren Bühnen-Datei kann ein eben
/// gelöschtes Bild vermissen — dann fehlt eine Kachel kurz; ein Neuaufbau folgt sofort.
public actor TopShelfImageStore {
    private let directoryURL: URL
    private let loadBytes: @Sendable (URL) async -> Data?
    private var fileManager: FileManager { .default }

    /// `directoryURL` ist das Bildverzeichnis selbst (`TopShelfStage.imageDirectoryURL`); in
    /// Tests ein Temp-Verzeichnis. Der Ladeweg ist injiziert, damit nichts im Test ins Netz geht.
    public init(directoryURL: URL, loadBytes: @escaping @Sendable (URL) async -> Data?) {
        self.directoryURL = directoryURL
        self.loadBytes = loadBytes
    }

    /// Sorgt dafür, dass zu `remoteURL` eine lokale Datei existiert, und nennt sie.
    /// `nil`, wenn nichts geladen, nichts dekodiert oder nichts geschrieben werden konnte.
    ///
    /// **Ein Fehlschlag bleibt folgenlos und wiederholbar** — es wird nichts vermerkt.
    ///
    /// **Zum Rennen:** Zwei gleichzeitige Aufrufe können beide an der Existenzprüfung vorbei
    /// (das `await` gibt den Aktor frei). Die eigentliche Garantie liegt in `writeAtomically`:
    /// Die erste Schreibung gewinnt, die zweite wird verworfen.
    public func ensureImage(for remoteURL: URL) async -> TopShelfImageFile? {
        guard let file = TopShelfImageFile(name: TopShelfImageFile.name(for: remoteURL)) else {
            return nil
        }
        if exists(fileURL(file)) { return file }
        guard let data = await loadBytes(remoteURL),
              let encoded = Self.encodeJPEG(from: data)
        else { return nil }
        guard writeAtomically(encoded, file: file) else { return nil }
        return file
    }

    /// Löscht jede `.jpg`, die nicht in `keeping` steht. `.tmp` (ein laufender Schreibvorgang)
    /// und Fremdes bleiben unangetastet.
    ///
    /// **Die Schonliste muss aus einem erfolgreichen Aufbau stammen:** Eine leere Liste aus
    /// einem Fehlschlag löschte sonst alle Bilder. Der Aufrufer trägt diese Verantwortung.
    public func sweep(keeping: Set<TopShelfImageFile>) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: nil
        ) else { return }
        let keptNames = Set(keeping.map(\.fileName))
        for entry in entries
        where entry.pathExtension == "jpg" && !keptNames.contains(entry.lastPathComponent) {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Entfernt alle Bilder (App-Reset, leere Bühne).
    public func removeAll() {
        sweep(keeping: [])
    }

    // MARK: - Innenleben

    private func fileURL(_ file: TopShelfImageFile) -> URL {
        TopShelfStage.imageURL(inDirectory: directoryURL, file: file)
    }

    /// Prozentkodierte Pfade verneinen Verzeichnisse mit Leerzeichen (B-652).
    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Erst daneben schreiben, dann an den Platz rücken: Der Leser im fremden Prozess sieht nie
    /// ein halbes Bild. Zwischen `exists` und `moveItem` liegt kein `await` — auf dem Aktor
    /// schiebt sich nichts dazwischen. `true`, wenn die Datei danach existiert.
    private func writeAtomically(_ data: Data, file: TopShelfImageFile) -> Bool {
        guard ActivityQuiesce.current.mayStart() else { return false }
        let destination = fileURL(file)
        let temporaryURL = directoryURL.appendingPathComponent("\(UUID().uuidString).tmp")
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: temporaryURL, options: .atomic)
            guard !exists(destination) else {
                try? fileManager.removeItem(at: temporaryURL)
                return true
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
            return true
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            return false
        }
    }

    /// Verkleinern auf `maxPixelSize` (längste Kante) und als JPEG neu kodieren, über ImageIO.
    /// Synchron aus `ensureImage` aufgerufen, läuft also auf dem Aktor — vertretbar bei höchstens
    /// 18 Bildern je Aufbau, die nach dem ersten Mal nur noch eine Existenzprüfung kosten.
    /// `nonisolated static` hält die Funktion frei von Aktor-Zustand und damit prüfbar.
    private nonisolated static func encodeJPEG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: TopShelfImageFile.maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let target = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            target, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: TopShelfImageFile.compressionQuality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return target as Data
    }
}
