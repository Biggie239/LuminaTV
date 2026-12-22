import CoreGraphics
import Foundation

/// Ergebnis von `PosterImagePreheater.warmDisk(url:)` (B-898 R3b).
public enum PosterDiskWarmResult: Equatable, Sendable {
    /// Ein brauchbarer Plattentreffer lag schon da; es wurde nichts geladen und nichts geschrieben.
    case alreadyOnDisk
    /// Neue Bytes wurden geholt, als Bild erkannt und auf die Platte gelegt.
    case stored
    /// Nichts zu tun: lokale Datei-Adresse oder kein Plattenspeicher.
    case notApplicable
    /// Die Bytes waren brauchbar, aber die Platte hat sie nicht angenommen (Vorbereitung gescheitert, Schreiben
    /// pausiert während eines Resets). **Nicht warm**, und ohne Fehlermerker: Die Adresse selbst taugt.
    case notStored
    /// Die Adresse taugt nicht (`definitive`) oder war gerade nicht erreichbar (`transient`); der
    /// Fehlermerker ist wie bei `prefetch` gesetzt.
    case terminalFailure(PosterFailureKind)
    case cancelled
}

/// **Das Gegenbild nur auf die Platte holen** (B-898 R3b, Plan 3.5 und Fassung 2, Punkt 3).
///
/// Unter „Automatisch“ zeigt dasselbe Fenster nach dem Drehen die andere Bildvariante. Damit das Drehen
/// ohne Netz auskommt, liegen deren Bytes vorher auf der Platte — **nicht im Arbeitsspeicher**: Das
/// Speicherbudget (`PosterCacheBudget`) hält nur die gezeichnete Darstellung, beide dekodiert zu
/// halten sprengte die Reserve der Bühne. Beim Drehen liest `prefetch` dann von der Platte und
/// dekodiert einmal.
@MainActor
extension PosterImagePreheater {
    /// Kantenlänge der Probedekodierung: klein genug, dass sie nichts kostet, groß genug, dass auch ein
    /// abgeschnittenes Bild scheitert.
    nonisolated private static let probeDecodeEdge = 32

    /// Holt die Bytes über denselben Byte-Weg wie `prefetch` (Flug, Sechser-Tor, Frist, Fehlermerker),
    /// prüft sie per Probedekodierung und legt sie auf die Platte.
    ///
    /// - Ein vorhandener, brauchbarer Plattentreffer gilt als warm; ein beschädigter wird verworfen und
    ///   neu geholt, ohne den Fehlermerker zu setzen (wie `loadFromDisk`).
    /// - **Auf der Platte liegt nie etwas, das als unbrauchbar bekannt ist** (B-723): Gespeichert wird erst
    ///   nach erfolgreicher Probedekodierung. Unlesbare Bytes setzen den Merker `definitive`.
    /// - Es entsteht kein Eintrag im Bildspeicher (`PosterImageCache`).
    /// - Lokale Datei-Adressen sind ausgenommen (`networkBackedDiskStore`).
    public func warmDisk(url: URL) async -> PosterDiskWarmResult {
        guard let diskStore = networkBackedDiskStore(for: url) else { return .notApplicable }
        if Task.isCancelled { return .cancelled }

        let now = clock.now
        if let remembered = failedUntil[url], now < remembered.expiry {
            return .terminalFailure(remembered.kind)
        }
        failedUntil[url] = nil

        if let hit = await existingDiskHit(for: url, in: diskStore) { return hit }

        do {
            return try await fetchAndStore(url, in: diskStore)
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            return remember(url, kind: .transient).asWarmResult
        }
    }

    /// Der Netzweg von `warmDisk`: Bytes holen, probieren, ablegen. Wirft bei Abbruch und bei fehlenden Bytes.
    private func fetchAndStore(_ url: URL, in diskStore: PosterDiskStore) async throws -> PosterDiskWarmResult {
        let data = try await bytes(for: url)
        try Task.checkCancellation()
        // Das Probeergebnis lokal halten und den Abbruch vor BEIDEN Ausgängen prüfen — wie beim regulären
        // Laden: Ein abgebrochener Lauf darf weder den Fehlermerker setzen (und damit den sichtbaren Abruf
        // derselben Adresse sperren) noch etwas ablegen.
        let decodable = await probe(data)
        try Task.checkCancellation()
        guard decodable else { return remember(url, kind: .definitive).asWarmResult }
        // Warm ist nur, was wirklich auf der Platte liegt.
        switch await diskStore.store(data, for: url) {
        case .written: return markWarm(url, as: .stored)
        case .alreadyPresent: return markWarm(url, as: .alreadyOnDisk)
        case .notWritten: return .notStored
        }
    }

    /// Ein vorhandener Plattentreffer: brauchbar → warm (`alreadyOnDisk`), beschädigt → verworfen und `nil`
    /// (weiter zum Netz), abgebrochen → `cancelled`.
    private func existingDiskHit(for url: URL, in diskStore: PosterDiskStore) async -> PosterDiskWarmResult? {
        // Wurde die Datei während der Probe von einem anderen Lauf ersetzt, wird der aktuelle Treffer erneut gelesen
        // (höchstens dreimal) — die späte Probe über die alten Bytes löscht die reparierte Datei nie.
        for _ in 0..<3 {
            guard let stored = await diskStore.data(for: url) else { return nil }
            if Task.isCancelled { return .cancelled }
            let decodable = await probe(stored)
            // Nach der Probe zuerst der Abbruch, dann erst Erfolg verbuchen oder die Datei verwerfen.
            if Task.isCancelled { return .cancelled }
            if decodable { return markWarm(url, as: .alreadyOnDisk) }
            if await diskStore.remove(url, ifMatching: stored) { return nil }
        }
        return nil
    }

    /// `true`, sobald `warmDisk` diese Adresse in dieser Sitzung als warm gemeldet hat — der messbare
    /// Zeitpunkt „vorgeladen“ (Fassung 2, Punkt 4): Wer früher dreht, bekommt einmal Nachladen.
    public func isWarmedOnDisk(_ url: URL) -> Bool {
        warmedOnDisk.contains(url)
    }

    private func probe(_ data: Data) async -> Bool {
        #if DEBUG
        if let warmProbe { return await warmProbe(data) }
        #endif
        return await Self.isDecodable(data)
    }

    private func markWarm(_ url: URL, as result: PosterDiskWarmResult) -> PosterDiskWarmResult {
        if warmedOnDisk.count >= Self.warmedOnDiskCapacity { warmedOnDisk.removeAll() }
        warmedOnDisk.insert(url)
        return result
    }

    nonisolated private static func isDecodable(_ data: Data) async -> Bool {
        await Task.detached(priority: .utility) {
            decodePosterImage(data: data, maxPixelSize: probeDecodeEdge) != nil
        }.value
    }
}

private extension PosterImagePrefetchResult {
    /// Der Fehlschlag von `remember(_:kind:)` in der Sprache von `warmDisk`.
    var asWarmResult: PosterDiskWarmResult {
        switch self {
        case .terminalFailure(let kind): .terminalFailure(kind)
        case .cancelled: .cancelled
        case .loaded: .stored
        }
    }
}
