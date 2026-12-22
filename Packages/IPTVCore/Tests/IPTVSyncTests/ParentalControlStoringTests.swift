import Foundation
import Testing
@testable import IPTVSync

/// Vertrag von `ParentalControlStoring`, belegt am Speicher-Double. Dieselben Zusagen prüft
/// `ParentalControlKeychainHostedTests` gegen den echten Schlüsselbund.
@Suite struct ParentalControlStoringTests {
    private func record() throws -> PINRecord {
        try PINHasher.makeRecord(for: #require(ParentalPIN("1234")), iterations: 1_000)
    }

    @Test func aFreshStoreReportsNotFoundForEverything() {
        let store = InMemoryParentalControlStore()
        #expect(store.loadPINRecord() == .notFound)
        #expect(store.loadAttemptState() == .notFound)
        #expect(store.loadLockList() == .notFound)
    }

    @Test func recordsRoundTrip() throws {
        let store = InMemoryParentalControlStore()
        let pin = try record()
        try store.savePINRecord(pin)
        #expect(store.loadPINRecord() == .found(pin))

        let attempts = PINAttemptState(failedAttempts: 3, lastFailure: Date(timeIntervalSince1970: 100))
        try store.saveAttemptState(attempts)
        #expect(store.loadAttemptState() == .found(attempts))
        try store.clearAttemptState()
        #expect(store.loadAttemptState() == .notFound)
    }

    @Test func unreadableIsItsOwnCaseNeverNotFound() {
        let store = InMemoryParentalControlStore()
        store.setPINRead(.unreadable)
        store.setLockListRead(.unreadable)
        #expect(store.loadPINRecord() != .notFound)
        #expect(store.loadLockList() != .notFound)
    }

    @Test func anUnknownVersionLockListIsNeverOverwritten() throws {
        let store = InMemoryParentalControlStore()
        store.setLockListRead(.unknownVersion(99))
        let list = try #require(ContentLockList())
        #expect(throws: ParentalControlStoreError.refusedToOverwrite) { try store.saveLockList(list) }
        #expect(store.loadLockList() == .unknownVersion(99))
    }

    @Test func aCorruptLockListMayBeRebuilt() throws {
        let store = InMemoryParentalControlStore()
        store.setLockListRead(.unreadable)
        let list = try #require(ContentLockList(locksSettings: false))
        try store.saveLockList(list)
        #expect(store.loadLockList() == .found(list))
    }

    @Test func aFailedWriteLeavesTheOldValue() throws {
        let store = InMemoryParentalControlStore()
        let first = try record()
        try store.savePINRecord(first)
        store.failNextWrite(with: .keychain(status: -25308))
        #expect(throws: ParentalControlStoreError.keychain(status: -25308)) {
            try store.savePINRecord(first)
        }
        #expect(store.loadPINRecord() == .found(first))
    }
}
