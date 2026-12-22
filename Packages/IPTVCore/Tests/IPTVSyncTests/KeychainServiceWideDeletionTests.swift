import Foundation
import Security
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct KeychainServiceWideDeletionTests {
    @Test func queryIsServiceWideAndAcceptsAnySynchronizableVariant() {
        let query = KeychainServiceWideDeletion.query()

        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(
            query[kSecAttrService as String] as? String
                == KeychainServiceWideDeletion.productionService
        )
        #expect(
            query[kSecAttrSynchronizable as String] as? String
                == kSecAttrSynchronizableAny as String
        )
        #expect(query[kSecAttrAccount as String] == nil)
        #expect(query.count == 3)
    }

    @Test func saveRefusesWhileAResetIsRunningWithoutTouchingTheKeychain() {
        let gate = ActivityQuiesce()
        gate.engage()
        ActivityQuiesce.$current.withValue(gate) {
            #expect(throws: ActivityQuiesced.self) {
                try KeychainCredentialStore(synchronizable: false).save(
                    credentialRef: UUID(), secret: Data("x".utf8)
                )
            }
        }
    }

    @Test func aDedicatedServiceNameDoesNotChangeTheSynchronizableRule() {
        let query = KeychainServiceWideDeletion.query(service: "de.lokalwerk.iptv.credentials.reset-test")
        #expect(query[kSecAttrService as String] as? String == "de.lokalwerk.iptv.credentials.reset-test")
        #expect(
            query[kSecAttrSynchronizable as String] as? String
                == kSecAttrSynchronizableAny as String
        )
    }

    @Test func remainingCountQueryAsksForOneItemWithoutReturningSecrets() {
        let query = KeychainServiceWideDeletion.remainingCountQuery()
        #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
        #expect(query[kSecReturnAttributes as String] as? Bool == true)
        #expect(query[kSecReturnData as String] == nil)
        #expect(
            query[kSecAttrSynchronizable as String] as? String
                == kSecAttrSynchronizableAny as String
        )
    }

    @Test func localResetQueryNeverMatchesSynchronizableItemsOnIOS() {
        let query = KeychainLocalDeletion.query()

        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrService as String] as? String == KeychainServiceWideDeletion.productionService)
        #if os(iOS)
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #else
        #expect(query[kSecAttrSynchronizable as String] as? String == kSecAttrSynchronizableAny as String)
        #endif
    }
}
