import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A, Plan 9b: Zeilen 22 und 23 sowie die verschärften Zeilen 11, 12 und 20 des
/// Eingabe-Alphabets — `hasMutated` erst nach tatsächlicher Mutation, Duplikate derselben ID,
/// Rücklesung nach dem Speichern, zurückgebliebenes Secret, gewähltes Ziel.
extension SourceMutationFunnelTests {
    // MARK: Zeile 22: hasMutated

    /// Eine zweite Quelle trägt dieselbe Referenz wie die (verschwundene) alte.
    struct KeptRef {
        let rig: FunnelRig
        let oldID: UUID
        let ref: UUID
    }

    private func keptRefFixture() async throws -> KeptRef {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        let ref = try #require(old.credentialRef)
        _ = try await rig.repo.add(kind: .xtream, displayName: "Zwei", credentialRef: ref)
        return KeptRef(rig: rig, oldID: old.id, ref: ref)
    }

    @Test func row22_aKeptSharedSecretDoesNotMakeTheCacheStepBinding() async throws {
        let fixture = try await keptRefFixture()
        let (rig, oldID, ref) = (fixture.rig, fixture.oldID, fixture.ref)
        // Zeile weg, Hinweis wird von der zweiten Quelle getragen; die Sitzung sperrt in der Cache-Phase.
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(oldID) }
            if step == .secretKept { await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: oldID, credentialHint: ref) == .refused)
        #expect(rig.hooks.clearCount == 0, "Cache unverändert")
        #expect(rig.store.value(ref) == Data("alt".utf8), "geteiltes Secret bleibt")
        await rig.unlock()
        let result = await rig.funnel.replace(
            staleID: oldID, credentialHint: ref, with: draft()
        )
        #expect(result == .refused(stale: .missing))
        #expect(rig.hooks.clearCount == 0)
        #expect(try await rig.count() == 1, "nur die zweite Quelle; keine Ersatzquelle")
        // Ein bestätigter Beginn trägt die Folgeoperationen wie in Zeile 2 zu Ende.
        await rig.unlock()
        rig.hooks.on { _ in }
        guard case .replaced = await rig.funnel.replace(staleID: oldID, credentialHint: ref, with: draft()) else {
            Issue.record("erwartet replaced"); return
        }
        #expect(rig.hooks.clearCount == 1)
        #expect(try await rig.count() == 2)
        #expect(rig.store.value(ref) == Data("alt".utf8), "das geteilte Secret bleibt auch danach")
    }

    @Test func row22_anOrdinaryCacheErrorBeforeTheFirstMutationDoesNotMakeTheStartBinding() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        rig.hooks.failCache(true)
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(old.id) }
            if step == .cacheClearFailed { await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: old.id, credentialHint: nil) == .alreadyMissing)
        await rig.unlock()
        let result = await rig.funnel.replace(staleID: old.id, credentialHint: nil, with: draft())
        #expect(result == .refused(stale: .missing), "kein Beginn ohne tatsächliche Mutation")
        #expect(try await rig.count() == 0, "keine Ersatzquelle")
        // Bleibt die Sitzung offen, läuft das Ersetzen (Freigabe wird an der Neuanlage selbst gefragt).
        await rig.unlock()
        rig.hooks.on { _ in }
        guard case .replaced = await rig.funnel.replace(staleID: old.id, credentialHint: nil, with: draft()) else {
            Issue.record("erwartet replaced"); return
        }
        #expect(try await rig.count() == 1)
    }

    @Test func row22_aFailedSecretRemovalDoesNotMakeTheStartBinding() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        let ref = try #require(old.credentialRef)
        rig.store.failRemovals(true)
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(old.id) }
            if step == .secretDeleteFailed { await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: old.id, credentialHint: ref) == .refused)
        #expect(rig.hooks.clearCount == 0)
        #expect(rig.store.value(ref) == Data("alt".utf8))
    }

    // MARK: Zeile 24: ein Nicht-Ereignis ist nie ein Beginn

    @Test func row24_aNoOpSecretRemovalDoesNotMakeTheCacheStepBinding() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        let ref = try #require(old.credentialRef)
        rig.store.delete(credentialRef: ref) // das Hinweis-Secret ist schon weg: Löschen meldet „nie da"
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(old.id) }
            if step == .secretAlreadyGone { await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: old.id, credentialHint: ref) == .refused)
        #expect(rig.hooks.steps.contains(.secretAlreadyGone))
        #expect(!rig.hooks.steps.contains(.secretDeleted), "kein Beweis einer Änderung")
        #expect(rig.hooks.clearCount == 0, "der Cache wurde nicht angefasst")
        await rig.unlock()
        #expect(await rig.funnel.replace(staleID: old.id, credentialHint: ref, with: draft()) == .refused(stale: .missing))
        #expect(try await rig.count() == 0, "keine Ersatzquelle")
    }

    @Test func row24_aNoOpCacheClearDoesNotMakeTheNewRowBinding() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        let ref = try #require(old.credentialRef)
        rig.store.delete(credentialRef: ref)
        rig.hooks.setCacheEmpty(true)
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(old.id) }
            if step == .cacheCleared { await rig.lock() } // Sperre nach dem leeren Cache, vor dem Einfügen
        }
        let result = await rig.funnel.replace(staleID: old.id, credentialHint: ref, with: draft())
        #expect(result == .refused(stale: .missing))
        #expect(try await rig.count() == 0, "nichts angelegt")
        // Ohne Sperre läuft derselbe Ablauf zu Ende (die Freigabe wird an der Neuanlage selbst gefragt).
        await rig.unlock()
        rig.hooks.on { _ in }
        guard case .replaced = await rig.funnel.replace(staleID: old.id, credentialHint: ref, with: draft()) else {
            Issue.record("erwartet replaced"); return
        }
        #expect(try await rig.count() == 1)
    }

    @Test func row24_aRealCacheClearStillCountsAsTheBindingStart() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        let ref = try #require(old.credentialRef)
        rig.store.delete(credentialRef: ref)
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(old.id) }
            if step == .cacheCleared { await rig.lock() }
        }
        guard case .replaced = await rig.funnel.replace(staleID: old.id, credentialHint: ref, with: draft()) else {
            Issue.record("erwartet replaced (Zeile 2 gilt nach einer echten Änderung)"); return
        }
        #expect(try await rig.count() == 1)
    }

    // MARK: Zeile 23: mehrere Zeilen derselben ID

    private func insertRows(_ rig: FunnelRig, id: UUID, refs: [UUID?]) throws {
        let context = ModelContext(rig.container)
        for (index, ref) in refs.enumerated() {
            let row = Source(kind: .xtream, displayName: "Eins", credentialRef: ref)
            row.id = id
            row.createdAt = Date(timeIntervalSince1970: TimeInterval(index + 1))
            context.insert(row)
        }
        try context.save()
    }

    private func rowCount(_ rig: FunnelRig, id: UUID) throws -> Int {
        try ModelContext(rig.container).fetch(FetchDescriptor<Source>()).filter { $0.id == id }.count
    }

    @Test func row23_deleteRemovesEveryRowOfTheIDAndTheSharedSecret() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        try rig.store.save(credentialRef: ref, secret: Data("alt".utf8))
        try insertRows(rig, id: id, refs: [ref, ref])
        #expect(await rig.funnel.delete(sourceID: id, credentialHint: nil) == .removed)
        #expect(try rowCount(rig, id: id) == 0, "alle Zeilen der Alt-ID sind weg")
        #expect(rig.store.value(ref) == nil)
        #expect(rig.hooks.clearCount == 1)
    }

    @Test func row23_deleteWithNilAndRefRowsRemovesBothAndKeepsARefAnotherIDNeeds() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        try rig.store.save(credentialRef: ref, secret: Data("alt".utf8))
        try insertRows(rig, id: id, refs: [nil, ref])
        _ = try await rig.repo.add(kind: .xtream, displayName: "Andere", credentialRef: ref)
        #expect(await rig.funnel.delete(sourceID: id, credentialHint: nil) == .removed)
        #expect(try rowCount(rig, id: id) == 0)
        #expect(rig.store.value(ref) == Data("alt".utf8), "eine überlebende Zeile braucht die Referenz")
        #expect(try await rig.count() == 1)
    }

    @Test func row23_replaceWithSharedRefRowsLeavesExactlyOneNewSource() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        try rig.store.save(credentialRef: ref, secret: Data("alt".utf8))
        try insertRows(rig, id: id, refs: [ref, ref])
        guard case .replaced(let snapshot) = await rig.funnel.replace(staleID: id, credentialHint: nil, with: draft()) else {
            Issue.record("erwartet replaced"); return
        }
        #expect(snapshot.id != id)
        #expect(try rowCount(rig, id: id) == 0)
        #expect(try await rig.count() == 1, "genau eine neue Quelle")
        #expect(rig.store.value(ref) == nil)
    }

    @Test func row23_replaceWithNilAndRefRowsLeavesExactlyOneNewSource() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        try rig.store.save(credentialRef: ref, secret: Data("alt".utf8))
        try insertRows(rig, id: id, refs: [nil, ref])
        guard case .replaced = await rig.funnel.replace(staleID: id, credentialHint: nil, with: draft()) else {
            Issue.record("erwartet replaced"); return
        }
        #expect(try rowCount(rig, id: id) == 0)
        #expect(try await rig.count() == 1)
        #expect(rig.store.value(ref) == nil)
    }

    // MARK: Zeile 11: Lesefehler nach dem Speichern

    @Test func row11_aFailingReadAfterTheCommitDoesNotRollBackASavedRow() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        await rig.repo.failAuthoritativeReads(after: 1) // die Lesung im Tor gelingt, jede weitere scheitert
        let result = await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8)))
        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(snapshot.displayName == "X")
        #expect(rig.store.value(ref) == Data("neu".utf8), "keine Rücknahme einer gespeicherten Zeile")
        #expect(try await rig.name(source.id) == "X")
        // Ohne Secret (Zeile zuerst).
        let rig2 = try FunnelRig()
        let source2 = try await rig2.seed()
        await rig2.repo.failAuthoritativeReads(after: 1)
        guard case .updated = await rig2.funnel.update(.init(id: source2.id, displayName: "Y", secret: nil)) else {
            Issue.record("erwartet updated"); return
        }
        #expect(try await rig2.name(source2.id) == "Y")
    }

    // MARK: Zeile 12: zurückgebliebenes Secret

    @Test func row12_createReportsALeftBehindSecretAndTheCleanUpIsRepeatable() async throws {
        let rig = try FunnelRig()
        await rig.repo.setInjectedFailure(.insert)
        rig.store.failRemovals(true)
        let result = await rig.funnel.create(draft())
        guard case .failedSecretLeftBehind(let ref) = result else { Issue.record("erwartet Teilfehler, war \(result)"); return }
        #expect(rig.store.value(ref) != nil, "das Secret liegt noch, und der Ausgang sagt es")
        #expect(try await rig.count() == 0)
        #expect(await rig.funnel.discardOrphanedSecret(credentialRef: ref) == false, "solange Entfernen scheitert")
        rig.store.failRemovals(false)
        #expect(await rig.funnel.discardOrphanedSecret(credentialRef: ref) == true)
        #expect(rig.store.value(ref) == nil)
    }

    @Test func row12_discardKeepsASecretSomeSourceStillReferences() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        #expect(await rig.funnel.discardOrphanedSecret(credentialRef: ref) == false)
        #expect(rig.store.value(ref) == Data("alt".utf8))
    }

    @Test func row12_replaceReportsALeftBehindSecretOfTheNewSource() async throws {
        let rig = try FunnelRig()
        let old = try await rig.seed()
        await rig.repo.setInjectedFailure(.insert)
        rig.store.failRemovals(true) // gilt auch für das Aufräumen des alten Secrets (best effort)
        let result = await rig.funnel.replace(staleID: old.id, credentialHint: old.credentialRef, with: draft())
        guard case .createFailedSecretLeftBehind(let ref) = result else {
            Issue.record("erwartet Teilfehler, war \(result)"); return
        }
        #expect(ref != old.credentialRef)
        #expect(rig.store.value(ref) != nil)
        #expect(try await rig.count() == 0, "alte Quelle bestätigt weg, keine neue")
        rig.store.failRemovals(false)
        #expect(await rig.funnel.discardOrphanedSecret(credentialRef: ref) == true)
    }

    // MARK: Zeile 20: gewähltes Ziel

    @Test func row20_aSelectedTargetThatIsNotTheAuthoritativeOneFailsWithoutAWrite() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let authoritative = try #require(source.credentialRef)
        let selected = UUID()
        let savesBefore = rig.store.saveCount
        let result = await rig.funnel.update(.init(
            id: source.id, displayName: nil, secret: Data("neu".utf8), expectedCredentialRef: selected
        ))
        #expect(result == .failed)
        #expect(rig.store.saveCount == savesBefore, "kein Schreibzugriff")
        #expect(rig.store.value(authoritative) == Data("alt".utf8))
        #expect(rig.store.value(selected) == nil)
        // Positivfall: gewähltes Ziel = maßgebliches Ziel.
        guard case .updated = await rig.funnel.update(.init(
            id: source.id, displayName: nil, secret: Data("neu".utf8), expectedCredentialRef: authoritative
        )) else { Issue.record("erwartet updated"); return }
        #expect(rig.store.value(authoritative) == Data("neu".utf8))
    }
}
