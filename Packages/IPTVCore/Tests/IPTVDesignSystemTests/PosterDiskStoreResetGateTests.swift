import Foundation
import Synchronization
import Testing
import IPTVModels
@testable import IPTVDesignSystem

/// Der Poster-Cache schreibt in genau das Verzeichnis, das der Reset löscht (B-728).
///
/// Anders als bei den Datenbank-Trichtern wird hier **still** verzichtet: Der Cache ist
/// best-effort und meldet ohnehin nur, ob etwas Neues entstand. Ein werfender Bild-Cache
/// wäre eine Vertragsänderung ohne Nutzen.
@Suite struct PosterDiskStoreResetGateTests {
    private func makeRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: "poster-reset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func storeWritesNothingWhileAResetIsRunning() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PosterDiskStore(root: root)
        let address = URL(string: "https://image.example/nach-dem-reset.jpg")!
        let gate = ActivityQuiesce()
        gate.engage()

        await ActivityQuiesce.$current.withValue(gate) {
            await store.store(Data(repeating: 7, count: 128), for: address)
            let stored = await store.data(for: address)
            #expect(stored == nil)
        }
    }

    @Test func theSameCallWritesWhenNoResetIsRunning() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PosterDiskStore(root: root)
        let address = URL(string: "https://image.example/vor-dem-reset.jpg")!

        await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            await store.store(Data(repeating: 7, count: 128), for: address)
            let stored = await store.data(for: address)
            #expect(stored != nil)
        }
    }

    /// Ein Schreiber, der die Sperre schon passiert hat, wenn der Reset beginnt.
    ///
    /// Der Schreiber wird mitten in seinem Actor-Aufruf angehalten — über die injizierbare Uhr,
    /// die `store()` nach dem Schreiben im selben, nicht unterbrechbaren Aufruf liest. Geprüft
    /// wird die Reihenfolge: Die Barriere kehrt erst zurück, nachdem der Schreiber freigegeben
    /// wurde. Danach legt kein weiterer Schreiber das gelöschte Verzeichnis wieder an.
    @Test func theBarrierWaitsForAWriterThatAlreadyPassedTheGate() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let gestartet = DispatchSemaphore(value: 0)
        let freigabe = DispatchSemaphore(value: 0)
        let ersterAufruf = Mutex(true)
        let reihenfolge = Mutex<[String]>([])
        let store = PosterDiskStore(root: root, now: {
            // Nur der erste Blick auf die Uhr hält an — spätere Aufrufe laufen durch.
            let haeltAn = ersterAufruf.withLock { erster in
                defer { erster = false }
                return erster
            }
            if haeltAn {
                gestartet.signal()
                freigabe.wait()
            }
            return Date()
        })
        let gate = ActivityQuiesce()

        try await ActivityQuiesce.$current.withValue(gate) {
            let schreiber = Task {
                await store.store(
                    Data(repeating: 7, count: 128), for: URL(string: "https://image.example/unterwegs.jpg")!
                )
            }
            await withCheckedContinuation { fortsetzung in
                DispatchQueue.global().async {
                    gestartet.wait()
                    fortsetzung.resume()
                }
            }
            gate.engage()
            let barriere = Task {
                await store.waitForInFlightWrite()
                reihenfolge.withLock { $0.append("barriere") }
            }
            try await Task.sleep(for: .milliseconds(100))
            #expect(reihenfolge.withLock { $0 }.isEmpty, "Die Barriere darf den laufenden Schreiber nicht überholen.")

            reihenfolge.withLock { $0.append("freigabe") }
            freigabe.signal()
            await barriere.value
            await schreiber.value
            #expect(reihenfolge.withLock { $0 } == ["freigabe", "barriere"])

            try FileManager.default.removeItem(at: root)
            await store.store(
                Data(repeating: 7, count: 128), for: URL(string: "https://image.example/zu-spaet.jpg")!
            )
        }

        #expect(!FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
    }
}
