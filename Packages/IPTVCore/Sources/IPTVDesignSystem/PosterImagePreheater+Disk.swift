import CoreGraphics
import Foundation

/// Der Plattenspeicher an der Naht des Ladewegs (B-723).
///
/// Eigener Dateischnitt, weil `PosterImagePreheater` sonst über die Längengrenze wächst. Getrennt
/// liegt nur der Quelltext; es ist derselbe Typ und dieselbe Entscheidung.
@MainActor
extension PosterImagePreheater {

    /// Nur Netz-Adressen. Die Downloads-Liste reicht `file://` durch denselben Ladeweg; eine
    /// zweite Kopie zählte gegen die 500-MB-Grenze und bliebe nach dem Löschen der Zeile liegen.
    /// Eine Tür für Lesen und Schreiben, sonst laufen zwei Prüfungen auseinander.
    func networkBackedDiskStore(for url: URL) -> PosterDiskStore? {
        url.isFileURL ? nil : diskStore
    }

    /// Der Plattentreffer: Bytes lesen, dekodieren, in den Arbeitsspeicher legen.
    ///
    /// `nil` heißt „weiter zum Netz" — und zwar in **beiden** Fällen, in denen die Platte nichts
    /// hergibt. Der zweite ist der wichtige: Sind die gespeicherten Bytes nicht dekodierbar, wird
    /// die Datei gelöscht und der Netzweg genommen, **ohne** `failedUntil` zu setzen. Ohne diese
    /// Ausnahme sperrte eine einzige beschädigte Datei — etwa aus einer abgeschnittenen
    /// Systemleerung — das Bild eine halbe Minute lang auch für das Netz.
    ///
    /// Abbruch hier selbst prüfen: Beim Treffer wird der Netzweg nie betreten. Ohne die Prüfung
    /// dekodiert ein weggescrolltes Feld die Datei und meldet Erfolg — ungedeckelt, weil das
    /// Sechser-Tor allein dem Netz gilt. Dieselben drei Stellen wie im Netzweg.
    func loadFromDisk(_ key: RequestKey, attempts: Int = 3) async -> PosterImagePrefetchResult? {
        guard let diskStore = networkBackedDiskStore(for: key.url) else { return nil }
        if Task.isCancelled { return .cancelled }
        guard let data = await diskStore.data(for: key.url) else { return nil }
        if Task.isCancelled { return .cancelled }
        let decoded = await Task.detached(priority: .utility) {
            decodePosterImage(
                data: data, maxPixelSize: key.requiredPixelSize, fillPixels: key.fillPixels
            )
        }.value
        if Task.isCancelled { return .cancelled }
        guard let decoded else {
            // Nur die Datei löschen, die wir geprüft haben (B-898 R3b): Hat inzwischen ein anderer
            // Lauf sie repariert, bleibt sie stehen, und der aktuelle Treffer wird erneut gelesen.
            if await diskStore.remove(key.url, ifMatching: data) || attempts <= 1 { return nil }
            return await loadFromDisk(key, attempts: attempts - 1)
        }
        PosterImageCache.shared.store(
            decoded.cgImage,
            for: key.url,
            requestedPixelSize: key.requiredPixelSize,
            sourcePixelSize: decoded.sourcePixelSize
        )
        return .loaded(fromDisk: true)
    }

    /// Wie `prefetch`, aber **nie über das Netz**: nur Arbeitsspeicher und Platte. `false`, wenn das Bild danach noch fehlt
    /// — nicht gespeichert, beschädigt (die Datei ist dann verworfen) oder abgebrochen.
    public func prefetchWithoutNetwork(
        url: URL, targetSize: CGSize, displayScale: CGFloat, fillsTarget: Bool = false
    ) async -> Bool {
        let key = RequestKey(
            url: url,
            requiredPixelSize: max(1, posterImageRequestPixelSize(targetSize: targetSize, displayScale: displayScale)),
            fillPixels: fillsTarget
                ? CGSize(width: targetSize.width * displayScale, height: targetSize.height * displayScale) : nil
        )
        if PosterImageCache.shared.hasImage(for: key) { return true }
        if case .loaded = await loadFromDisk(key) { return true }
        return false
    }
}
