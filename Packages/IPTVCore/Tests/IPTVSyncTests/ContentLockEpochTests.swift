import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7a: Die Lese-Epoche veröffentlichter Daten und der Abdruck des Sperrstands.
struct ContentLockEpochTests {
    private let source = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

    private func epoch(_ snapshot: ContentLockSnapshot, _ catalog: Int) -> ContentLockEpoch {
        ContentLockEpoch(scope: ContentLockScope(snapshot: snapshot), catalog: catalog)
    }

    private var list: ContentLockList { ContentLockList()! }

    /// Alle vier Sperrstände mal Zähler gleich oder ungleich.
    @Test func permitsDataTable() {
        struct Case { let current: ContentLockSnapshot; let built: ContentLockSnapshot; let sameCounter: Bool; let permitted: Bool }
        let other = ContentLockSnapshot.enforced(ContentLockList(locksRecognizedAdult: false)!)
        let cases: [Case] = [
            // offene Stände: immer
            Case(current: .off, built: .off, sameCounter: true, permitted: true),
            Case(current: .off, built: .enforced(list), sameCounter: false, permitted: true),
            Case(current: .unlocked, built: .lockEverything, sameCounter: false, permitted: true),
            Case(current: .unlocked, built: .unlocked, sameCounter: true, permitted: true),
            // greifende Stände: nur identischer Stand UND identischer Zähler
            Case(current: .enforced(list), built: .enforced(list), sameCounter: true, permitted: true),
            Case(current: .enforced(list), built: .enforced(list), sameCounter: false, permitted: false),
            Case(current: .enforced(list), built: other, sameCounter: true, permitted: false),
            Case(current: .enforced(list), built: .unlocked, sameCounter: true, permitted: false),
            Case(current: .lockEverything, built: .lockEverything, sameCounter: true, permitted: true),
            Case(current: .lockEverything, built: .lockEverything, sameCounter: false, permitted: false),
            Case(current: .lockEverything, built: .enforced(list), sameCounter: true, permitted: false)
        ]
        for testCase in cases {
            let now = epoch(testCase.current, 3)
            let built = epoch(testCase.built, testCase.sameCounter ? 3 : 2)
            #expect(now.permitsData(builtFor: built) == testCase.permitted)
        }
        #expect(!epoch(.enforced(list), 0).permitsData(builtFor: nil))
        #expect(epoch(.off, 0).permitsData(builtFor: nil))
    }

    // MARK: - Modell

    @MainActor
    private func model(existingPIN: String?) async throws -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if let existingPIN {
            store.setPINRead(.found(try ParentalControlModelTests.record(for: existingPIN)))
        }
        let model = ParentalControlModel(
            store: store, authenticator: FakeDeviceOwnerAuthenticator(), isOffered: true
        )
        await model.load()
        return model
    }

    /// Ohne PIN ändert ein Import die Epoche nicht: keine Ansicht lädt deshalb neu.
    @MainActor
    @Test func catalogChangeLeavesTheEpochConstantWithoutAnEnforcingLock() async throws {
        let noPIN = try await model(existingPIN: nil)
        let before = noPIN.lockEpoch
        noPIN.noteCatalogChanged()
        #expect(noPIN.lockEpoch == before)
        #expect(noPIN.lockEpoch.catalog == 0)

        let open = try await model(existingPIN: "5678")
        _ = await open.verify(ParentalControlModelTests.pin("5678"))
        #expect(open.lockSnapshot == .unlocked)
        let openBefore = open.lockEpoch
        open.noteCatalogChanged()
        #expect(open.lockEpoch == openBefore)
    }

    /// Unter greifender Sperre steigt die Epoche mit jedem Katalog-Commit; Wieder-Sperren ändert sie ebenso.
    @MainActor
    @Test func catalogChangeMovesTheEpochWhileEnforcing() async throws {
        let locked = try await model(existingPIN: "5678")
        let before = locked.lockEpoch
        locked.noteCatalogChanged()
        #expect(locked.lockEpoch != before)
        #expect(!locked.lockEpoch.permitsData(builtFor: before))
        #expect(locked.lockEpoch.permitsData(builtFor: locked.lockEpoch))

        _ = await locked.verify(ParentalControlModelTests.pin("5678"))
        let open = locked.lockEpoch
        locked.relock()
        #expect(!locked.lockEpoch.permitsData(builtFor: open))
    }
}
