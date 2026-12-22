import Foundation
import Testing
@testable import IPTVSync

/// B-906 PR A: Das Tor je sensiblem Bereich (Plan 3.1) als Tabelle über alle Zustände, dazu die
/// Berechtigung (Token) aus 3.2 und der Sondereinstieg „PIN vergessen?" (9a Punkt 2).
@MainActor
@Suite struct ParentalSensitiveGateTests {
    typealias Rig = ParentalControlModelTests.Rig

    private static func pin(_ digits: String) -> ParentalPIN { ParentalControlModelTests.pin(digits) }

    private static let pageAndLocks: [ParentalSensitiveArea] = [.parentalControlPage, .contentLocks]
    private static let sourcesAndReset: [ParentalSensitiveArea] = [.sourceManagement, .appReset]

    private func expectAll(
        _ areas: [ParentalSensitiveArea], _ rig: Rig, _ expected: ParentalSettingsGate,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for area in areas {
            #expect(rig.model.gate(for: area) == expected, "\(area)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Tabelle 3.1

    @Test func buildWithoutParentalControlIsOpenEverywhere() async throws {
        let rig = try Rig(offered: false, existingPIN: "1234")
        expectAll(ParentalSensitiveArea.allCases, rig, .open)
        await rig.model.load()
        expectAll(ParentalSensitiveArea.allCases, rig, .open)
    }

    @Test func notLoadedModelIsLoadingEverywhere() throws {
        let rig = try Rig(existingPIN: "1234")
        expectAll(ParentalSensitiveArea.allCases, rig, .loading)
    }

    @Test func withoutPINEverythingIsOpen() async throws {
        let rig = try Rig()
        await rig.model.load()
        expectAll(ParentalSensitiveArea.allCases, rig, .open)
    }

    @Test func openSessionIsOpenEverywhere() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        expectAll(ParentalSensitiveArea.allCases, rig, .open)
    }

    @Test func unreadableStoreIsUnavailableEverywhere() async throws {
        let rig = try Rig()
        rig.store.setPINRead(.unreadable)
        await rig.model.load()
        expectAll(ParentalSensitiveArea.allCases, rig, .unavailable)
    }

    @Test func lockedWithSwitchOnLocksEverything() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(rig.model.lockList.locksSettings)
        expectAll(ParentalSensitiveArea.allCases, rig, .locked)
    }

    @Test func lockedWithSwitchOffLeavesSourcesAndResetOpen() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(await rig.model.setLocksSettings(false))
        rig.model.relock()
        expectAll(Self.pageAndLocks, rig, .locked)
        expectAll(Self.sourcesAndReset, rig, .open)
    }

    @Test func lockedWithUnreadableOrNewerListIsFailClosedEvenIfSwitchWasOff() async throws {
        for read in [ParentalLockListRead.unreadable, .unknownVersion(9)] {
            let rig = try Rig(existingPIN: "1234")
            rig.store.setLockListRead(read)
            await rig.model.load()
            expectAll(ParentalSensitiveArea.allCases, rig, .locked)
        }
    }

    @Test func reLockingClosesTheGatesAgain() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        expectAll(ParentalSensitiveArea.allCases, rig, .open)
        rig.model.appEnteredBackground()
        expectAll(ParentalSensitiveArea.allCases, rig, .locked)
    }

    // MARK: - Berechtigung (Token)

    @Test func authorizationExistsOnlyWhereTheGateIsOpen() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        for area in ParentalSensitiveArea.allCases {
            #expect(rig.model.authorization(for: area) == nil, "\(area)")
        }
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        for area in ParentalSensitiveArea.allCases {
            let token = try #require(rig.model.authorization(for: area), "\(area)")
            #expect(token.permits(area))
        }
    }

    @Test func authorizationCarriesOnlyItsOwnArea() async throws {
        let rig = try Rig()
        await rig.model.load()
        for area in ParentalSensitiveArea.allCases {
            let token = try #require(rig.model.authorization(for: area))
            for other in ParentalSensitiveArea.allCases where other != area {
                #expect(!token.permits(other), "\(area) darf nicht \(other)")
                #expect(throws: ParentalSensitiveRefusal.self) { try token.require(other) }
            }
            #expect(!token.isForgottenPINLocalReset)
        }
    }

    @Test func authorizationIsGoneAfterBackgroundAndStaysNilWhileLoading() async throws {
        let rig = try Rig(existingPIN: "1234")
        #expect(rig.model.authorization(for: .appReset) == nil)
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(rig.model.authorization(for: .sourceManagement) != nil)
        rig.model.appEnteredBackground()
        #expect(rig.model.authorization(for: .sourceManagement) == nil)
    }

    @Test func systemAuthorizationCoversOnlyTheSourceFunnels() {
        let token = ParentalSensitiveAuthorization.system(.activeSourceReconciliation)
        #expect(token.permits(.sourceManagement))
        #expect(!token.permits(.appReset))
        #expect(!token.permits(.parentalControlPage))
        #expect(!token.permits(.contentLocks))
        #expect(!token.isForgottenPINLocalReset)
    }

    @Test func forgottenPINTokenCoversOnlyLocalReset() {
        let token = ParentalSensitiveAuthorization.forgottenPINLocalReset
        #expect(token.isForgottenPINLocalReset)
        #expect(token.permits(.appReset))
        for area in ParentalSensitiveArea.allCases where area != .appReset {
            #expect(!token.permits(area), "\(area)")
        }
    }

    @Test func userActionAcceptsOnlyAnAreaTokenForTheSameArea() async throws {
        let rig = try Rig()
        await rig.model.load()
        let own = try #require(rig.model.authorization(for: .sourceManagement))
        try own.requireUserAction(.sourceManagement)
        #expect(throws: ParentalSensitiveRefusal.self) { try own.requireUserAction(.appReset) }
        // Weder `.system` noch der Sondereinstieg sind eine Nutzeraktion an „Quellen".
        #expect(throws: ParentalSensitiveRefusal.self) {
            try ParentalSensitiveAuthorization.system(.deferredSwitchResume).requireUserAction(.sourceManagement)
        }
        #expect(throws: ParentalSensitiveRefusal.self) {
            try ParentalSensitiveAuthorization.forgottenPINLocalReset.requireUserAction(.appReset)
        }
    }

    @Test func requireThrowsTheRefusedArea() throws {
        let token = ParentalSensitiveAuthorization.forgottenPINLocalReset
        do {
            try token.require(.sourceManagement)
            Issue.record("Hätte verweigern müssen")
        } catch let refusal as ParentalSensitiveRefusal {
            #expect(refusal.area == .sourceManagement)
        }
    }
}
