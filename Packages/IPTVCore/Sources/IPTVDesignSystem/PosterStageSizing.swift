import CoreGraphics
import Foundation

/// **Breiten der Bühnen-Plakate mit gedeckelten Netzprüfungen** (B-882 PR 2).
///
/// Reine Ablauflogik: Die eigentliche Größenabfrage kommt als Closure
/// (`PosterImagePreheater.sourcePixelSize(for:allowNetwork:)`), damit der Deckel ohne Netz prüfbar
/// ist. Die Merkliste des Preheaters sorgt dafür, dass **bekannte Adressen nie erneut** gefragt
/// werden — hier zählt nur, wie oft ein Aufbau ins Netz geht (Anbieter drosseln, B-664).
public enum PosterStageSizing {
    /// Höchstens so viele Netzprüfungen je Bühnenaufbau (Plan B-882).
    public static let networkBudgetPerBuild = 24

    public struct Source<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let url: URL

        public init(id: ID, url: URL) {
            self.id = id
            self.url = url
        }
    }

    /// Pixelbreiten der Quellen. Je Adresse zuerst ohne Netz (Merkliste, Platte); nur wenn das
    /// nichts liefert **und** `allowNetwork` gilt **und** noch Budget da ist, ein Netzversuch.
    /// Ein Netzversuch kostet auch dann eine Einheit, wenn er scheitert. Unbekannte Breiten fehlen
    /// im Ergebnis. Doppelte Adressen werden nur einmal geprüft.
    @MainActor
    public static func widths<ID: Hashable & Sendable>(
        for sources: [Source<ID>],
        allowNetwork: Bool,
        networkBudget: Int = networkBudgetPerBuild,
        lookup: @MainActor (_ url: URL, _ allowNetwork: Bool) async -> CGSize?
    ) async -> [ID: Int] {
        var remaining = max(networkBudget, 0)
        var byURL: [URL: Int?] = [:]
        var result: [ID: Int] = [:]
        for source in sources {
            if Task.isCancelled { return result }
            let width: Int?
            if let known = byURL[source.url] {
                width = known
            } else {
                var size = await lookup(source.url, false)
                if size == nil, allowNetwork, remaining > 0, !Task.isCancelled {
                    remaining -= 1
                    size = await lookup(source.url, true)
                }
                width = size.map { Int($0.width.rounded()) }
                byURL[source.url] = .some(width)
            }
            if let width { result[source.id] = width }
        }
        return result
    }
}
