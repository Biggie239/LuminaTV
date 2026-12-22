import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A, Plan 9b: Zeilen 1, 9, 11 (verschärft) und 19–21 des Eingabe-Alphabets —
/// Nebenwirkungen vor der Freigabe, Rücknahme bei Schlüsselbundfehlern, erste Mutation am Cache,
/// Duplikate und gemeinsame Referenzen.
extension SourceMutationFunnelTests {
    // MARK: Zeile 1: nichts vor der Freigabe schreibt

    @Test func row01_closedSessionNeverMigratesFromTheSecondaryStore() async throws {
        let primary = FunnelMemoryStore()
        let secondary = FunnelMemoryStore()
        let rig = try FunnelRig(primary: primary, secondary: secondary)
        let ref = UUID()
        try secondary.save(credentialRef: ref, secret: Data("alt".utf8))
        let id = try await rig.repo.add(kind: .xtream, displayName: "Alt", credentialRef: ref)
        await rig.lock()
        #expect(await rig.funnel.update(.init(id: id, displayName: "X", secret: Data("neu".utf8))) == .refused)
        #expect(primary.saveCount == 0, "kein einziger Schreibaufruf vor der Freigabe")
        #expect(primary.isEmpty, "der primäre Store bleibt leer (keine Migration)")
        #expect(secondary.value(ref) == Data("alt".utf8))
        // Mit offener Sitzung schreibt der Trichter (Positivfall) und nimmt den Altwert aus dem Fallback.
        await rig.unlock()
        guard case .updated = await rig.funnel.update(.init(id: id, displayName: "X", secret: Data("neu".utf8))) else {
            Issue.record("erwartet updated"); return
        }
        #expect(primary.value(ref) == Data("neu".utf8))
    }

    // MARK: Zeile 9: beide Teilschritte beobachtbar

    @Test func row09_bothCleanUpSubstepsAreObservableAndBestEffort() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        rig.store.failRemovals(true)
        rig.hooks.failCache(true)
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .removed)
        #expect(rig.hooks.steps.contains(.secretDeleteFailed), "Schlüsselbund-Löschfehler ist beobachtbar")
        #expect(rig.hooks.steps.contains(.cacheClearFailed), "Cache-Fehler ist beobachtbar")
        #expect(try await rig.count() == 0)
    }

    // MARK: Zeile 11: Rücknahme

    @Test func row11_confirmedAbsentPriorSecretIsRemovedAgainOnARowFailure() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.store.delete(credentialRef: ref) // Zeile mit Referenz, aber bestätigt kein Secret
        await rig.repo.setInjectedFailure(.applyEdit)
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .failed)
        #expect(rig.store.value(ref) == nil, "weder neues noch altes Secret bleibt")
        #expect(rig.hooks.steps.contains(.secretRestored))
    }

    @Test func row11_unreadablePriorStateIsNeverOverwritten() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        let savesBefore = rig.store.saveCount
        rig.store.markUnreadable(ref)
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .failed)
        #expect(rig.store.saveCount == savesBefore, "vor jeder Mutation abgebrochen")
        #expect(rig.store.value(ref) == Data("alt".utf8))
        #expect(try await rig.name(source.id) == "Alt")
    }

    @Test func row11_failedCompensationIsReportedAndNotPretendedAway() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        await rig.repo.setInjectedFailure(.applyEdit)
        rig.store.allowSaves(1) // das neue Secret gelingt, das Zurückschreiben des alten nicht
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .rollbackFailed)
        #expect(rig.store.value(ref) == Data("neu".utf8), "der Teilzustand wird nicht kaschiert")
        // Ohne altes Secret scheitert das Entfernen.
        let rig2 = try FunnelRig()
        let source2 = try await rig2.seed()
        let ref2 = try #require(source2.credentialRef)
        rig2.store.delete(credentialRef: ref2)
        await rig2.repo.setInjectedFailure(.applyEdit)
        rig2.store.failRemovals(true)
        #expect(await rig2.funnel.update(.init(id: source2.id, displayName: "X", secret: Data("neu".utf8))) == .rollbackFailed)
    }

    // MARK: Zeile 19: erste Mutation am Cache

    @Test func row19_missingRowWithoutHintRechecksTheGrantBeforeTheCacheMutation() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        // Zeile weg, kein Hinweis; die Sperre kommt, bevor der Cache etwas verändert.
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(source.id) }
            if step == .referenceRead { await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .refused)
        #expect(rig.hooks.clearCount == 0, "Cache unverändert")
        await rig.unlock()
        let result = await rig.funnel.replace(
            staleID: source.id, credentialHint: nil,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("neu".utf8))
        )
        #expect(result == .refused(stale: .missing))
        #expect(rig.hooks.clearCount == 0)
        #expect(try await rig.count() == 0, "keine neue Quelle")
    }

    // MARK: Zeile 20: maßgebliche Zeile

    private func insertDuplicates(_ rig: FunnelRig, id: UUID, ref: UUID?) throws {
        let context = ModelContext(rig.container)
        let withoutRef = Source(kind: .xtream, displayName: "Eins", credentialRef: nil)
        withoutRef.id = id
        withoutRef.createdAt = Date(timeIntervalSince1970: 1)
        context.insert(withoutRef)
        if let ref {
            let withRef = Source(kind: .xtream, displayName: "Eins", credentialRef: ref)
            withRef.id = id
            withRef.createdAt = Date(timeIntervalSince1970: 2)
            context.insert(withRef)
        }
        try context.save()
    }

    @Test func row20_syncDuplicatesWriteTheSecretAtTheAuthoritativeRef() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        let ref = UUID()
        try insertDuplicates(rig, id: id, ref: ref)
        let result = await rig.funnel.update(.init(id: id, displayName: nil, secret: Data("neu".utf8)))
        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(snapshot.credentialRef == ref)
        #expect(rig.store.value(ref) == Data("neu".utf8), "Erfolg heißt: Nutzlast am bestätigten Ziel gespeichert")
    }

    @Test func row20_aSecretOnlyJobWithoutAResolvableRefFailsForThatID() async throws {
        let rig = try FunnelRig()
        let id = UUID()
        try insertDuplicates(rig, id: id, ref: nil)
        #expect(await rig.funnel.update(.init(id: id, displayName: nil, secret: Data("neu".utf8))) == .failed)
        #expect(rig.store.isEmpty, "kein Secret ohne Ziel")
    }

    // MARK: Zeile 21: gemeinsame Referenz

    struct SharedRef {
        let rig: FunnelRig
        let first: UUID
        let second: UUID
        let ref: UUID
    }

    private func sharedRefRig() async throws -> SharedRef {
        let rig = try FunnelRig()
        let ref = UUID()
        try rig.store.save(credentialRef: ref, secret: Data("geteilt".utf8))
        let first = try await rig.repo.add(kind: .xtream, displayName: "A", credentialRef: ref)
        let second = try await rig.repo.add(kind: .m3uURL, displayName: "B", credentialRef: ref)
        return SharedRef(rig: rig, first: first, second: second, ref: ref)
    }

    @Test func row21_deleteKeepsASecretAnotherExistingSourceStillReferences() async throws {
        let shared = try await sharedRefRig()
        let (rig, first, second, ref) = (shared.rig, shared.first, shared.second, shared.ref)
        #expect(await rig.funnel.delete(sourceID: first, credentialHint: ref) == .removed)
        #expect(rig.store.value(ref) == Data("geteilt".utf8))
        #expect(await rig.funnel.delete(sourceID: second, credentialHint: ref) == .removed)
        #expect(rig.store.value(ref) == nil, "die letzte Quelle räumt das Secret")
        // Auch der Hinweis-Weg (Zeile schon weg) lässt ein noch gebrauchtes Secret stehen.
        let shared2 = try await sharedRefRig()
        let (rig2, first2, ref2) = (shared2.rig, shared2.first, shared2.ref)
        try rig2.removeRowExternally(first2)
        #expect(await rig2.funnel.delete(sourceID: first2, credentialHint: ref2) == .alreadyMissing)
        #expect(rig2.store.value(ref2) == Data("geteilt".utf8))
    }

    @Test func row21_replaceKeepsASharedSecretAndUpdateRejectsAnAmbiguousJob() async throws {
        let shared = try await sharedRefRig()
        let (rig, first, second, ref) = (shared.rig, shared.first, shared.second, shared.ref)
        // Ändern: mehrdeutig, vor jeder Mutation abgewiesen (nichts zu überschreiben, nichts zurückzurollen).
        let savesBefore = rig.store.saveCount
        #expect(await rig.funnel.update(.init(id: first, displayName: nil, secret: Data("neu".utf8))) == .failed)
        #expect(await rig.funnel.update(.init(id: second, displayName: nil, secret: Data("neu".utf8))) == .failed)
        #expect(rig.store.saveCount == savesBefore)
        #expect(rig.store.value(ref) == Data("geteilt".utf8))
        // Ersetzen: das gemeinsame Secret bleibt für die andere Quelle.
        let result = await rig.funnel.replace(
            staleID: first, credentialHint: ref,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("frisch".utf8))
        )
        guard case .replaced = result else { Issue.record("erwartet replaced, war \(result)"); return }
        #expect(rig.store.value(ref) == Data("geteilt".utf8))
        // Name ohne Secret bleibt möglich.
        guard case .updated = await rig.funnel.update(.init(id: second, displayName: "B2", secret: nil)) else {
            Issue.record("Namensänderung ohne Secret"); return
        }
    }
}
