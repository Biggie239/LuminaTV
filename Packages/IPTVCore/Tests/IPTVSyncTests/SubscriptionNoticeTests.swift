import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-892: Laufzeit laut Anbieter für Einstellungen und Quellen-Details.
@Suite("Abo-Ablauf")
struct SubscriptionNoticeTests {
    private let expiry = Date(timeIntervalSince1970: 1_796_000_400)

    @Test("Abgelaufen ab der Ablaufsekunde, nicht davor")
    func expiresAtTheExactSecond() throws {
        let status = try #require(SubscriptionStatus(kind: .xtream, expiresAt: expiry, isTrial: false))
        #expect(!status.isExpired(at: expiry.addingTimeInterval(-1)))
        #expect(status.isExpired(at: expiry))
        #expect(status.isExpired(at: expiry.addingTimeInterval(86_400)))
    }

    @Test("Ablauf um Mitternacht: letzter gültiger Tag ist der Vortag")
    func midnightExpiry() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let status = try #require(SubscriptionStatus(kind: .xtream, expiresAt: midnight, isTrial: false))
        #expect(calendar.component(.day, from: status.lastValidMoment) == 30)
    }

    @Test("Schranke: nur Xtream mit bekanntem Datum")
    func statusGate() {
        #expect(SubscriptionStatus(kind: .xtream, expiresAt: expiry, isTrial: false) != nil)
        #expect(SubscriptionStatus(kind: .xtream, expiresAt: nil, isTrial: true) == nil)
        #expect(SubscriptionStatus(kind: .m3uURL, expiresAt: expiry, isTrial: false) == nil)
        #expect(SubscriptionTrialLabel.shows(kind: .xtream, isTrial: true))
        #expect(!SubscriptionTrialLabel.shows(kind: .m3uURL, isTrial: true))
        #expect(!SubscriptionTrialLabel.shows(kind: .xtream, isTrial: false))
    }

    @Test("Der Reset räumt den Altbestand des entfallenen Hinweises weiter auf")
    func resetCoversLegacyKeys() {
        let legacy = "subscriptionNoticeDismissal.\(UUID().uuidString.lowercased())"
        #expect(SourceScopedDefaultsReset.keyPrefixes.contains { legacy.hasPrefix($0) })
        #expect(SourceScopedDefaultsReset.keys.contains("subscriptionNoticeRevision"))
    }
}
