import Foundation
import Testing
@testable import IPTVMetadata

@Suite struct DetailSessionCacheTests {

    private let sourceA = UUID()
    private let sourceB = UUID()

    private func key(
        _ itemID: String, source: UUID, policy: String = "an-an-an-an"
    ) -> DetailSessionKey {
        DetailSessionKey(sourceID: source, itemID: itemID, policyFingerprint: policy)
    }

    @Test func aStoredDetailIsReturned() {
        var cache = DetailSessionCache<String>(capacity: 10)
        cache.store("Panel-Antwort", for: key("42", source: sourceA))

        #expect(cache.value(for: key("42", source: sourceA)) == "Panel-Antwort")
    }

    @Test func aChangedPolicyFingerprintIsADifferentState() {
        var cache = DetailSessionCache<String>(capacity: 10)
        cache.store("mit Anreicherung", for: key("42", source: sourceA))

        #expect(cache.value(for: key("42", source: sourceA, policy: "aus-aus-aus-aus")) == nil)
    }

    @Test func theOldestStateFallsWhenTheCapacityIsReached() {
        var cache = DetailSessionCache<String>(capacity: 2)
        cache.store("eins", for: key("1", source: sourceA))
        cache.store("zwei", for: key("2", source: sourceA))
        cache.store("drei", for: key("3", source: sourceA))

        #expect(cache.count == 2)
        #expect(cache.value(for: key("1", source: sourceA)) == nil)
        #expect(cache.value(for: key("2", source: sourceA)) == "zwei")
        #expect(cache.value(for: key("3", source: sourceA)) == "drei")
    }

    /// Ein erneutes Ablegen desselben Titels darf den Deckel nicht schleichend aufbrauchen —
    /// sonst räumte eine mehrfach geöffnete Detailseite fremde Stände aus dem Speicher.
    @Test func storingTheSameItemTwiceDoesNotConsumeCapacityTwice() {
        var cache = DetailSessionCache<String>(capacity: 2)
        cache.store("eins", for: key("1", source: sourceA))
        cache.store("eins, neu", for: key("1", source: sourceA))
        cache.store("zwei", for: key("2", source: sourceA))

        #expect(cache.count == 2)
        #expect(cache.value(for: key("1", source: sourceA)) == "eins, neu")
        #expect(cache.value(for: key("2", source: sourceA)) == "zwei")
    }

    @Test func aCapacityBelowOneStillHoldsOneState() {
        var cache = DetailSessionCache<String>(capacity: 0)
        cache.store("eins", for: key("1", source: sourceA))

        #expect(cache.value(for: key("1", source: sourceA)) == "eins")
    }

    @Test func removeAllForgetsStates() {
        var cache = DetailSessionCache<String>(capacity: 10)
        cache.store("eins", for: key("1", source: sourceA))
        cache.removeAll()

        #expect(cache.count == 0)
        #expect(cache.value(for: key("1", source: sourceA)) == nil)
    }

    @Test func removingOneSourceLeavesTheOthers() {
        var cache = DetailSessionCache<String>(capacity: 10)
        cache.store("eins", for: key("1", source: sourceA))
        cache.store("zwei", for: key("2", source: sourceB))
        cache.remove(sourceID: sourceA)

        #expect(cache.value(for: key("1", source: sourceA)) == nil)
        #expect(cache.value(for: key("2", source: sourceB)) == "zwei")
    }
}
