import Testing
import Foundation
@testable import IPTVProviders

/// B-892: Ablaufdatum, Testzugang und Einstufung aus der Anmeldeantwort.
@Suite("Xtream — Abo-Laufzeit")
struct XtreamSubscriptionTests {
    private func userInfo(_ json: String) throws -> XtreamUserInfo {
        let response = try JSONDecoder().decode(XtreamAuthResponse.self, from: Data(json.utf8))
        return try #require(response.userInfo)
    }

    @Test("exp_date-Rohwerte", arguments: [
        ("1893456000", 1_893_456_000.0),
        (" 1893456000 ", 1_893_456_000.0),
        ("1893456000.75", 1_893_456_000.0),
        ("1893456000000", 1_893_456_000.0)
    ])
    func parsesTimestamps(raw: String, expected: Double) {
        #expect(XtreamExpiry.date(fromRaw: raw) == Date(timeIntervalSince1970: expected))
    }

    @Test("Unbekannte exp_date-Werte → nil", arguments: [
        nil, "", "   ", "0", "null", "unlimited", "-5", "12345", "2026-12-31", "nan", "inf"
    ] as [String?])
    func unknownValuesAreNil(raw: String?) {
        #expect(XtreamExpiry.date(fromRaw: raw) == nil)
    }

    @Test("exp_date und is_trial als Zahl werfen nicht mehr")
    func numericFieldsDecode() throws {
        let info = try userInfo("""
        { "user_info": { "auth": 1, "status": "Active", "exp_date": 1893456000, "is_trial": 1 } }
        """)
        #expect(info.expiresAt == Date(timeIntervalSince1970: 1_893_456_000))
        #expect(info.isTrialAccount)
    }

    @Test("exp_date null und fehlend → nil, kein Testzugang")
    func nullAndMissing() throws {
        let info = try userInfo(#"{ "user_info": { "auth": 1, "exp_date": null } }"#)
        #expect(info.expiresAt == nil)
        #expect(!info.isTrialAccount)
    }

    @Test("is_trial-Werte", arguments: [("1", true), ("true", true), ("TRUE", true), ("0", false), ("", false), ("yes", false)])
    func trialValues(raw: String, expected: Bool) {
        let info = XtreamUserInfo(username: nil, auth: 1, status: nil, expDate: nil, isTrial: raw)
        #expect(info.isTrialAccount == expected)
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var past: String { String(Int(now.timeIntervalSince1970) - 60) }
    private var future: String { String(Int(now.timeIntervalSince1970) + 86_400) }

    @Test("status Expired gewinnt auch bei auth 1")
    func expiredStatusWins() {
        for auth in [0, 1] {
            let info = XtreamUserInfo(username: nil, auth: auth, status: " Expired ", expDate: future, isTrial: nil)
            #expect(info.standing(now: now) == .expired)
        }
    }

    @Test("auth 1 bleibt aktiv, auch bei vergangenem Datum (Geräteuhr)")
    func authOneIsActive() {
        let info = XtreamUserInfo(username: nil, auth: 1, status: "Active", expDate: past, isTrial: nil)
        #expect(info.standing(now: now) == .active)
    }

    @Test("auth 0 mit vergangenem Datum → expired, sonst rejected")
    func authZero() {
        #expect(XtreamUserInfo(username: nil, auth: 0, status: nil, expDate: past, isTrial: nil).standing(now: now) == .expired)
        #expect(XtreamUserInfo(username: nil, auth: 0, status: nil, expDate: future, isTrial: nil).standing(now: now) == .rejected)
        #expect(XtreamUserInfo(username: nil, auth: 0, status: "Disabled", expDate: nil, isTrial: nil).standing(now: now) == .rejected)
    }

    @Test("authenticate wirft accountExpired für beide Panel-Stile")
    func authenticateThrowsExpired() async throws {
        for json in [
            #"{ "user_info": { "auth": 1, "status": "Expired" } }"#,
            #"{ "user_info": { "auth": 0, "exp_date": "1000000000" } }"#
        ] {
            let client = XtreamClient(
                host: "provider.example", port: 8080, username: "u", password: "p",
                transport: HTTPTransport { _ in Data(json.utf8) }
            )
            do {
                _ = try await client.authenticate()
                Issue.record("authenticate() hätte werfen müssen")
            } catch XtreamError.accountExpired {
                // erwartet
            } catch {
                Issue.record("Falscher Fehler: \(error)")
            }
        }
    }
}
