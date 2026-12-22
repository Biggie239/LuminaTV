import Foundation

/// Gemeinsamer Zähler der Kartenlader-Tests. Die Antworten des Kartenladers stehen im
/// `TMDBLoaderBed`; vom früheren TheTVDB-Prüfstand (bis B-902 PR 8) blieb nur dieser Zähler.
enum LoaderBed {
    final class AccessCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }
}
