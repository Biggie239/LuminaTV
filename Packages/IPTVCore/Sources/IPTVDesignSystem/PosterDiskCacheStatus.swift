import Foundation
import Observation

/// Buchhaltung der Einstellungszeile für den Poster-Speicher (B-723).
///
/// Messen und Leeren gehören einmal hierher, nicht in jede Fläche. Zwischen Messung und
/// Zuweisung liegt ein Wartepunkt — tippt jemand in der Lücke auf Leeren, darf die alte
/// Messung den frischen Stand nicht überschreiben.
@MainActor
@Observable
public final class PosterDiskCacheStatus {
    public private(set) var occupiedBytes: Int?
    public private(set) var isClearing = false

    private var generation = 0
    private let store: PosterDiskStore

    public init(store: PosterDiskStore = .shared) {
        self.store = store
    }

    public func refresh() async {
        let generation = self.generation
        let gemessen = await store.measuredTotalBytes()
        guard generation == self.generation else { return }
        occupiedBytes = gemessen
    }

    public func clear() async {
        isClearing = true
        generation &+= 1
        await store.clear()
        await refresh()
        isClearing = false
    }
}
