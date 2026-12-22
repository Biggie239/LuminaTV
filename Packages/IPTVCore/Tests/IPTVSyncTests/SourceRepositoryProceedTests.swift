import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A: Die Freigabe wird **nach dem Warten** im Tor und unmittelbar vor der
/// ersten Mutation noch einmal gefragt. Das Tor wird von einer anderen Schreiboperation gehalten,
/// währenddessen sperrt die Sitzung wieder.
@MainActor
@Suite struct SourceRepositoryProceedTests {
    /// Veränderlicher Stand der Freigabe, auf dem Hauptakteur gelesen.
    @MainActor final class Permission {
        var isOpen = true
    }

    /// Hält das Nutzerdaten-Tor einer Quelle, bis `release()` gerufen wird.
    actor GateHolder {
        private var entered = false
        private var released = false
        func hold(sourceID: UUID) async throws {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
                entered = true
                while !released { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        func waitUntilEntered() async {
            while !entered { try? await Task.sleep(for: .milliseconds(10)) }
        }
        func release() { released = true }
    }

    private func proceed(_ permission: Permission) -> SourceWriteProceed {
        { permission.isOpen }
    }

    @Test func deleteKeepsTheSourceWhenTheSessionLocksWhileItWaitsAtTheGate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Bleibt", credentialRef: UUID())
        let permission = Permission()
        let holder = GateHolder()
        let holding = Task { try await holder.hold(sourceID: id) }
        await holder.waitUntilEntered()

        let deletion = Task { try await repo.delete(id: id, proceed: proceed(permission)) }
        try await Task.sleep(for: .milliseconds(150)) // die Löschung steht jetzt in der Schlange
        permission.isOpen = false // Sperre während des Wartens
        await holder.release()
        try await holding.value

        #expect(try await deletion.value == .refused(rowPresent: true))
        #expect(try await repo.count() == 1)
        #expect(try await repo.source(id: id)?.displayName == "Bleibt")
    }

    @Test func deleteRunsAfterTheWaitWhenTheSessionStayedOpen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Weg", credentialRef: UUID())
        let permission = Permission()
        let holder = GateHolder()
        let holding = Task { try await holder.hold(sourceID: id) }
        await holder.waitUntilEntered()
        let deletion = Task { try await repo.delete(id: id, proceed: proceed(permission)) }
        try await Task.sleep(for: .milliseconds(150))
        await holder.release()
        try await holding.value
        _ = try await deletion.value
        #expect(try await repo.count() == 0)
    }

    @Test func renameAndDetailsRefuseWithoutChangingTheNameWhenLocked() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Alt", credentialRef: UUID())
        let permission = Permission()
        permission.isOpen = false
        await #expect(throws: ParentalSensitiveRefusal.self) {
            try await repo.applyEdit(
                id: id, displayName: "Neu", epgOverrideExpected: nil, proceed: proceed(permission)
            )
        }
        await #expect(throws: ParentalSensitiveRefusal.self) {
            try await repo.applyEdit(
                id: id, displayName: "Neu", epgOverrideExpected: true, proceed: proceed(permission)
            )
        }
        #expect(try await repo.source(id: id)?.displayName == "Alt")
        permission.isOpen = true
        try await repo.applyEdit(id: id, displayName: "Neu", epgOverrideExpected: nil, proceed: proceed(permission))
        #expect(try await repo.source(id: id)?.displayName == "Neu")
    }

    @Test func deleteRefusesEvenWhenTheRowVanishedWhileWaitingAndTheSessionLocked() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Weg", credentialRef: UUID())
        let permission = Permission()
        let holder = GateHolder()
        let holding = Task { try await holder.hold(sourceID: id) }
        await holder.waitUntilEntered()
        let deletion = Task { try await repo.delete(id: id, proceed: proceed(permission)) }
        try await Task.sleep(for: .milliseconds(150))
        // Die Zeile verschwindet (Abgleich), die Sitzung sperrt — beides während des Wartens.
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) }
        try context.save()
        permission.isOpen = false
        await holder.release()
        try await holding.value
        // Kein stiller Erfolg: Folgearbeit (Secret, Cache, Neuanlage) bekäme sonst eine Freigabe, die es nicht gibt.
        #expect(try await deletion.value == .refused(rowPresent: false))
    }

    @Test func deleteReportsAlreadyMissingWhenTheRowVanishedAndTheSessionStayedOpen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Weg", credentialRef: UUID())
        let permission = Permission()
        let holder = GateHolder()
        let holding = Task { try await holder.hold(sourceID: id) }
        await holder.waitUntilEntered()
        let deletion = Task { try await repo.delete(id: id, proceed: proceed(permission)) }
        try await Task.sleep(for: .milliseconds(150))
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) }
        try context.save()
        await holder.release()
        try await holding.value
        #expect(try await deletion.value == .alreadyMissing)
    }

    @Test func deleteReportsRemovedForAnExistingRow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let ref = UUID()
        let id = try await repo.add(kind: .xtream, displayName: "Weg", credentialRef: ref)
        #expect(try await repo.delete(id: id, proceed: { true }) == .removed(credentialRefs: [ref]))
        #expect(try await repo.delete(id: id, proceed: { true }) == .alreadyMissing)
    }
}
