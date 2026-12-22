import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 1: Rückbau und wiederaufnehmbarer Rückbau der Adressfassungen (A19, A20, R3-2) sowie
/// Reset-Sicherheit des Schreibens (Plan §8 Nr. 13).
@Suite struct EPGAddressRecoveryTests {
    private let address = "https://example.test/guide.xml?key=geheim"
    private struct Injected: Error {}

    @Test func aFailedInsertRemovesExactlyTheJustWrittenVersion() async throws {
        // A19: Eine vorhandene (fremde) Fassung bleibt stehen.
        let device = try EPGDevice()
        let entry = try await device.repository.create(name: "A", address: address)
        let existing = try device.versions(of: entry)
        await device.repository.setBeforeRowInsert { throw Injected() }
        await #expect(throws: Injected.self) {
            try await device.repository.setAddress(entryID: entry, address: address + "&n=2")
        }
        await device.repository.setBeforeRowInsert(nil)
        #expect(try device.versions(of: entry) == existing)
        #expect(try device.store.pendingWrites().isEmpty)
        #expect(try await device.repository.address(entryID: entry) == address)
    }

    @Test func aFailedCreateLeavesNothingBehind() async throws {
        let device = try EPGDevice()
        await device.repository.setBeforeRowInsert { throw Injected() }
        await #expect(throws: Injected.self) { try await device.repository.create(name: nil, address: address) }
        #expect(device.backend.count == 0)
        #expect(try await device.allRows().isEmpty)
    }

    @Test func aCrashBetweenVersionAndRowIsCleanedAtTheNextStart() async throws {
        // R3-2: Vermerk gesetzt, Fassung geschrieben, Zeile nie eingefügt; dann „Neustart“.
        let device = try EPGDevice()
        let entry = UUID(), version = UUID()
        try device.store.markPending(entryID: entry, version: version)
        try device.store.save(entryID: entry, address: address, version: version)
        #expect(try device.versions(of: entry) == [version])

        let restarted = try device.restarted()
        #expect(try await restarted.repository.recoverPendingWrites() == 1)
        #expect(try restarted.versions(of: entry).isEmpty)
        #expect(try restarted.store.pendingWrites().isEmpty)
        #expect(try await restarted.repository.recoverPendingWrites() == 0)
    }

    @Test func aVersionWithItsRowSurvivesRecovery() async throws {
        // Absturz nach dem Einfügen, vor dem Löschen des Vermerks: Fassung bleibt, Vermerk fällt.
        let device = try EPGDevice()
        let entry = try await device.repository.create(name: "A", address: address)
        let version = try #require(device.versions(of: entry).first)
        try device.store.markPending(entryID: entry, version: version)

        let restarted = try device.restarted()
        #expect(try await restarted.repository.recoverPendingWrites() == 0)
        #expect(try restarted.versions(of: entry) == [version])
        #expect(try restarted.store.pendingWrites().isEmpty)
    }

    @Test func aRollbackThatCannotRemoveKeepsTheNoteForTheNextStart() async throws {
        let device = try EPGDevice()
        await device.repository.setBeforeRowInsert { throw Injected() }
        device.backend.setFailRemovals(true)
        await #expect(throws: Injected.self) { try await device.repository.create(name: nil, address: address) }
        await device.repository.setBeforeRowInsert(nil)
        device.backend.setFailRemovals(false)
        #expect(try device.store.pendingWrites().count == 1)

        let restarted = try device.restarted()
        #expect(try await restarted.repository.recoverPendingWrites() == 1)
        #expect(device.backend.count == 0)
    }

    @Test func theNoteExistsWhileTheVersionIsBeingWritten() async throws {
        let device = try EPGDevice()
        let store = device.store
        let observed = Observed()
        await device.repository.setBeforeRowInsert {
            observed.pendingDuringWrite = (try? store.pendingWrites().count) ?? -1
        }
        _ = try await device.repository.create(name: nil, address: address)
        #expect(observed.pendingDuringWrite == 1)
        #expect(try device.store.pendingWrites().isEmpty)
    }

    @Test func theNoteIsDeviceLocalAndNeverSynchronised() async throws {
        let device = try EPGDevice()
        let entry = UUID(), version = UUID()
        try device.store.markPending(entryID: entry, version: version)
        let account = EPGAddressAccount.pending(entryID: entry, version: version)
        #expect(device.backend.isLocal(account: account) == true)
        #expect(device.backend.syncableAccounts().isEmpty)
        // Fassungen dagegen sind synchronisierbar (iPhone, iPad).
        let id = try await device.repository.create(name: nil, address: address)
        let versionAccount = EPGAddressAccount.version(entryID: id, version: try #require(device.versions(of: id).first))
        #expect(device.backend.isLocal(account: versionAccount) == false)
    }

    @Test func anOrphanedVersionFallsWithItsSourceViaThePrefix() async throws {
        // A20: Abbruch zwischen Schlüsselbund und Einfügen, ohne dass der Rückbau lief.
        let device = try EPGDevice()
        let entry = try await device.repository.create(name: "A", address: address)
        try device.store.save(entryID: entry, address: address + "&verwaist", version: UUID())
        #expect(try device.versions(of: entry).count == 2)
        try await device.repository.delete(entryID: entry)
        #expect(try device.versions(of: entry).isEmpty)
    }

    // MARK: - Reset-Abbruch mit gescheitertem Entfernen

    @Test func aResetDuringTheWriteWhoseRemovalFailsKeepsTheNoteAndRecoveryRemovesExactlyThatVersion() async throws {
        let device = try EPGDevice()
        let foreign = try device.store.save(entryID: UUID(), address: "https://fremd.test/x.xml")
        let gate = ActivityQuiesce()
        // Der Reset beginnt, sobald die Fassung (nicht der Vermerk) geschrieben ist; das Entfernen scheitert.
        device.backend.setAfterWrite { account in
            guard account.hasPrefix("epg.") else { return }
            gate.engage()
        }
        let text = address
        let repository = device.repository
        let backend = device.backend
        await ActivityQuiesce.$current.withValue(gate) {
            backend.setFailRemovals(true)
            await #expect(throws: ActivityQuiesced.self) { try await repository.create(name: nil, address: text) }
        }
        backend.setFailRemovals(false)
        backend.setAfterWrite(nil)
        // Die Fassung der gescheiterten Anlage steht noch, der Vermerk ebenfalls.
        #expect(try device.store.pendingWrites().count == 1)
        let orphan = try #require(device.store.pendingWrites().first)
        #expect(device.store.versionState(entryID: orphan.entryID, version: orphan.version) == .present)

        let restarted = try device.restarted()
        #expect(try await restarted.repository.recoverPendingWrites() == 1)
        #expect(restarted.store.versionState(entryID: orphan.entryID, version: orphan.version) == .absent)
        #expect(try restarted.store.pendingWrites().isEmpty)
        // Eine fremde Fassung bleibt unberührt.
        #expect(try restarted.backend.accounts().contains { $0.hasSuffix(foreign.uuidString) })
        #expect(try await restarted.allRows().isEmpty)
    }

    @Test func aResetDuringTheWriteWithSuccessfulRemovalLeavesNoNote() async throws {
        let device = try EPGDevice()
        let gate = ActivityQuiesce()
        device.backend.setAfterWrite { account in
            if account.hasPrefix("epg.") { gate.engage() }
        }
        let text = address
        let repository = device.repository
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { try await repository.create(name: nil, address: text) }
        }
        #expect(try device.store.pendingWrites().isEmpty)
        #expect(device.backend.count == 0)
    }

    @Test func aVersionThatIsUnreadableIsNeverTreatedAsAbsent() async throws {
        let device = try EPGDevice()
        let entry = UUID(), version = UUID()
        try device.store.save(entryID: entry, address: address, version: version)
        device.backend.setFailReads(true)
        #expect(device.store.versionState(entryID: entry, version: version) == .unreadable)
        device.backend.setFailReads(false)
        #expect(device.store.versionState(entryID: entry, version: version) == .present)
        #expect(device.store.versionState(entryID: entry, version: UUID()) == .absent)
    }

    // MARK: - Reset

    @Test func writingDuringAResetLeavesNothing() async throws {
        let gate = ActivityQuiesce()
        gate.engage()
        let device = try EPGDevice()
        let text = address
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { try await device.repository.create(name: nil, address: text) }
            #expect(throws: ActivityQuiesced.self) { try device.store.save(entryID: UUID(), address: text) }
        }
        #expect(device.backend.count == 0)
        #expect(try await device.allRows().isEmpty)
    }

    @Test func aResetThatStartsDuringTheWriteRemovesTheOwnVersion() throws {
        let gate = ActivityQuiesce()
        let backend = MemoryEPGAddressAccounts()
        let store = EPGAddressStore(backend: backend)
        backend.setAfterWrite { _ in gate.engage() }
        let text = address
        ActivityQuiesce.$current.withValue(gate) {
            #expect(throws: ActivityQuiesced.self) { try store.save(entryID: UUID(), address: text) }
        }
        #expect(backend.count == 0)
    }
}

private final class Observed: @unchecked Sendable {
    var pendingDuringWrite = -2
}
