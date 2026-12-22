import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A, Plan 9b: Zeilen 10–18 des Eingabe-Alphabets (Fehler, Nebenläufigkeit, Abbruch,
/// Wiederholung) sowie Tor-Reihenfolge, Rollback und Fenster. Fortsetzung von `SourceMutationFunnelTests`.
extension SourceMutationFunnelTests {
    @Test func row10_secretWriteFailureLeavesTheRowUntouched() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        rig.store.failSaves(true)
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .failed)
        #expect(await rig.funnel.create(draft()) == .failed)
        #expect(try await rig.name(source.id) == "Alt")
        #expect(try await rig.count() == 1)
    }

    @Test func row11_rowWriteFailureAfterTheSecretRestoresTheOldSecret() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        await rig.repo.setInjectedFailure(.applyEdit)
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .failed)
        #expect(rig.store.value(ref) == Data("alt".utf8))
        #expect(try await rig.name(source.id) == "Alt")
    }

    @Test func row12_createFailureLeavesNeitherRowNorSecret() async throws {
        let rig = try FunnelRig()
        let stale = try await rig.seed()
        for failure in [SourceRepository.InjectedFailure.insert, .insertSave] {
            await rig.repo.setInjectedFailure(failure)
            #expect(await rig.funnel.create(draft()) == .failed)
        }
        #expect(try await rig.count() == 1)
        // Ersetzen: alte Quelle bestätigt weg, nichts angelegt.
        await rig.repo.setInjectedFailure(.insertSave)
        #expect(await rig.funnel.replace(staleID: stale.id, credentialHint: nil, with: draft()) == .createFailed)
        #expect(try await rig.count() == 0)
        #expect(rig.store.isEmpty, "weder Zeile noch Secret")
    }

    @Test func row13_deleteAndUpdateRunSerially() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        async let deleted = rig.funnel.delete(sourceID: source.id, credentialHint: nil)
        async let updated = rig.funnel.update(.init(id: source.id, displayName: "Neu", secret: Data("neu".utf8)))
        let (d, u) = await (deleted, updated)
        #expect(d == .removed)
        switch u {
        case .updated, .sourceMissing: break
        default: Issue.record("unerwartet: \(u)")
        }
        #expect(try await rig.count() == 0)
        #expect(rig.store.isEmpty, "Das Secret wird nie neu angelegt")
    }

    @Test func row14_twoDeletesYieldRemovedAndAlreadyMissing() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        async let first = rig.funnel.delete(sourceID: source.id, credentialHint: nil)
        async let second = rig.funnel.delete(sourceID: source.id, credentialHint: nil)
        let results = await [first, second]
        #expect(results.contains(.removed))
        #expect(results.contains(.alreadyMissing))
    }

    @Test func row15_replaceAndUpdateRunSerially() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        async let replaced = rig.funnel.replace(staleID: source.id, credentialHint: nil, with: draft())
        async let updated = rig.funnel.update(.init(id: source.id, displayName: "Neu", secret: Data("neu".utf8)))
        let (r, u) = await (replaced, updated)
        guard case .replaced = r else { Issue.record("erwartet replaced, war \(r)"); return }
        switch u {
        case .updated, .sourceMissing: break
        default: Issue.record("unerwartet: \(u)")
        }
        #expect(try await rig.count() == 1)
    }

    @Test func row16_twoUpdatesBothFinishAndTheLastWinsConsistently() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        async let first = rig.funnel.update(.init(id: source.id, displayName: "Eins", secret: Data("eins".utf8)))
        async let second = rig.funnel.update(.init(id: source.id, displayName: "Zwei", secret: Data("zwei".utf8)))
        let results = await [first, second]
        for result in results {
            guard case .updated = result else { Issue.record("erwartet updated, war \(result)"); return }
        }
        let name = try #require(try await rig.name(source.id))
        let secret = rig.store.value(ref)
        #expect((name == "Eins" && secret == Data("eins".utf8)) || (name == "Zwei" && secret == Data("zwei".utf8)))
    }

    @Test func row17_cancellingTheCallingTaskHasNoEffectOnTheJob() async throws {
        let rig = try FunnelRig()
        let funnel = rig.funnel
        let caller = Task { await funnel.create(SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("neu".utf8))) }
        caller.cancel()
        let result = await caller.value
        guard case .created(let snapshot) = result else { Issue.record("erwartet created, war \(result)"); return }
        #expect(try await rig.name(snapshot.id) == "Neu")
    }

    @Test func row18_retryAfterRefusalDeleteFailureOrCreateFailureYieldsExactlyOneReplacement() async throws {
        // nach Zeile 4 (Verweigerung)
        let rig = try FunnelRig()
        let stale = try await rig.seed()
        await rig.lock()
        #expect(await rig.funnel.replace(staleID: stale.id, credentialHint: nil, with: draft()) == .refused(stale: .present))
        await rig.unlock()
        guard case .replaced = await rig.funnel.replace(staleID: stale.id, credentialHint: nil, with: draft()) else {
            Issue.record("Wiederholung nach Verweigerung"); return
        }
        #expect(try await rig.count() == 1)
        // nach Zeile 8 (Löschfehler)
        let rig2 = try FunnelRig()
        let stale2 = try await rig2.seed()
        await rig2.repo.setInjectedFailure(.delete)
        #expect(await rig2.funnel.replace(staleID: stale2.id, credentialHint: nil, with: draft()) == .deleteFailed)
        await rig2.repo.setInjectedFailure(nil)
        guard case .replaced = await rig2.funnel.replace(staleID: stale2.id, credentialHint: nil, with: draft()) else {
            Issue.record("Wiederholung nach Löschfehler"); return
        }
        #expect(try await rig2.count() == 1)
        // nach Zeile 12 (Anlegefehler): alte Quelle ist weg, die Wiederholung legt genau eine an
        let rig3 = try FunnelRig()
        let stale3 = try await rig3.seed()
        await rig3.repo.setInjectedFailure(.insertSave)
        #expect(await rig3.funnel.replace(staleID: stale3.id, credentialHint: nil, with: draft()) == .createFailed)
        await rig3.repo.setInjectedFailure(nil)
        guard case .replaced = await rig3.funnel.replace(staleID: stale3.id, credentialHint: stale3.credentialRef, with: draft()) else {
            Issue.record("Wiederholung nach Anlegefehler"); return
        }
        #expect(try await rig3.count() == 1)
    }

    // MARK: Zusätzlich

    @Test func gateOrderLifecycleThenSyncedUserDataDoesNotDeadlock() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        // Ein fremder Schreiber hält das Nutzerdaten-Tor derselben Quelle, solange der Trichter bereits
        // das Lebenszyklus-Tor hält; danach darf alles ohne Verklemmung durchlaufen.
        let entered = FunnelFlag()
        let release = FunnelFlag()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: source.id, on: .syncedUserData) {
                entered.set()
                while !release.isSet { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        while !entered.isSet { try await Task.sleep(for: .milliseconds(10)) }
        let funnel = rig.funnel
        let id = source.id
        let deletion = Task { await funnel.delete(sourceID: id, credentialHint: nil) }
        let update = Task { await funnel.update(.init(id: id, displayName: "X", secret: nil)) }
        try await Task.sleep(for: .milliseconds(150))
        release.set()
        try await holder.value
        #expect(await deletion.value == .removed)
        let updated = await update.value
        #expect(updated == .sourceMissing || { if case .updated = updated { return true } else { return false } }())
    }

    @Test func insertRollsBackOnSaveFailureAndApplyEditReportsMissing() async throws {
        let rig = try FunnelRig()
        await rig.repo.setInjectedFailure(.insertSave)
        await #expect(throws: SourceRepository.InjectedStoreFailure.self) {
            _ = try await rig.repo.insert(
                id: UUID(), kind: .xtream, displayName: "X", credentialRef: nil, epgOverrideExpected: nil
            )
        }
        #expect(try await rig.count() == 0)
        await rig.repo.setInjectedFailure(nil)
        let result = try await rig.repo.applyEdit(id: UUID(), displayName: "X", epgOverrideExpected: nil)
        #expect(result == .missing)
    }

    @Test func insertWritesNameMarkerAndReferenceInOneStep() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        let snapshot = try await rig.repo.insert(
            id: id, kind: .m3uURL, displayName: "A", credentialRef: ref, epgOverrideExpected: true
        )
        #expect(snapshot.id == id && snapshot.credentialRef == ref && snapshot.epgOverrideSetAt != nil)
    }
}
