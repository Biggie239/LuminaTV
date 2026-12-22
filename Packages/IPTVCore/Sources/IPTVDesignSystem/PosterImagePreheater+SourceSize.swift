import CoreGraphics
import Foundation
import ImageIO

/// Die Größenprüfung für die Plakat-Bühne (B-882): Wie breit ist das Quellbild einer Adresse?
///
/// Eigener Dateischnitt wie `+Disk`. `decodePosterImage` bleibt unverändert (B-823).
@MainActor
extension PosterImagePreheater {
    /// Deckel der Merkliste: Eine lange Sitzung über einen großen Katalog darf sie nicht ungebremst
    /// wachsen lassen. Ist er voll, wird sie geleert — sie ist eine reine Ersparnis.
    static let knownSourceSizesCapacity = 20_000

    /// Quellabmessungen in Pixeln, oder `nil`, wenn sie (noch) nicht zu bestimmen sind.
    ///
    /// Reihenfolge: Sitzungs-Merkliste → Kopfdaten der Platte (ohne Dekodieren, nur
    /// `CGImageSource`-Eigenschaften) → Netz. Das Netz läuft über **denselben** Byte-Weg wie
    /// `prefetch` (Flug-Zusammenfassung, Sechser-Tor, Frist, Fehlermerker) und nur bei
    /// `allowNetwork`. `file://`-Adressen zählen als lokal und brauchen es nicht. Ein Fehlschlag
    /// setzt denselben Merker wie `prefetch`; eine bekannte Fehladresse wird nicht erneut gefragt.
    /// Jede gefundene Größe wird gemerkt — auch eine zu kleine.
    public func sourcePixelSize(for url: URL, allowNetwork: Bool) async -> CGSize? {
        if let known = knownSourceSizes[url] { return known }
        if Task.isCancelled { return nil }

        if let diskStore = networkBackedDiskStore(for: url),
           let data = await diskStore.data(for: url) {
            if Task.isCancelled { return nil }
            if let size = Self.headerPixelSize(of: data) {
                return rememberSourceSize(size, for: url)
            }
        }
        guard allowNetwork || url.isFileURL else { return nil }

        return await sizeFromNetwork(for: url)
    }

    /// Der Netzweg über den gemeinsamen Byte-Weg; beachtet und setzt den Fehlermerker.
    private func sizeFromNetwork(for url: URL) async -> CGSize? {
        if let remembered = failedUntil[url], clock.now < remembered.expiry { return nil }
        failedUntil[url] = nil
        do {
            let data = try await bytes(for: url)
            try Task.checkCancellation()
            guard let size = Self.headerPixelSize(of: data) else {
                _ = remember(url, kind: .definitive)
                return nil
            }
            return rememberSourceSize(size, for: url)
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            _ = remember(url, kind: .transient)
            return nil
        }
    }

    private func rememberSourceSize(_ size: CGSize, for url: URL) -> CGSize {
        if knownSourceSizes.count >= Self.knownSourceSizesCapacity { knownSourceSizes.removeAll() }
        knownSourceSizes[url] = size
        return size
    }

    /// Nur die Kopfdaten: kein Dekodieren, kein Pixelpuffer.
    nonisolated private static func headerPixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return posterSourcePixelSize(of: source)
    }
}
