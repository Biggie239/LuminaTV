import Foundation
import Testing
@testable import IPTVProviders

/// B-891: Archiv-Adresse (`timeshift`) und das Feld `server_info.timezone`.
@Suite("Archiv-Adresse und Serverzeitzone (B-891)")
struct XtreamArchiveURLTests {
    private let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!

    private func client(user: String = "user", pass: String = "pass") -> XtreamClient {
        XtreamClient(
            host: "host", port: 8080, username: user, password: pass,
            transport: HTTPTransport { _ in Data() }
        )
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))!
    }

    @Test("Pfad: Minuten, Zeitstempel in Serverzeit, Kennung und .ts")
    func basicPath() throws {
        // 12:00 UTC im Januar = 13:00 in Amsterdam (Winterzeit).
        let url = try client().archiveURL(
            streamID: 4711, start: utc(2026, 1, 15, 12, 0), durationMinutes: 45, serverTimeZone: amsterdam
        )
        #expect(url.absoluteString == "http://host:8080/timeshift/user/pass/45/2026-01-15:13-00/4711.ts")
    }

    @Test("Sekunden werden abgeschnitten, Format ist nullgefüllt")
    func secondsTruncatedAndZeroPadded() throws {
        let url = try client().archiveURL(
            streamID: 1, start: utc(2026, 2, 3, 4, 5, 59), durationMinutes: 7, serverTimeZone: amsterdam
        )
        #expect(url.absoluteString == "http://host:8080/timeshift/user/pass/7/2026-02-03:05-05/1.ts")
    }

    @Test("Frühjahr: Sekunde vor und nach der Umstellung (02:00 -> 03:00)")
    func springTransition() throws {
        // 2026-03-29 01:00 UTC ist der Umstellungsmoment.
        let before = try client().archiveURL(
            streamID: 1, start: utc(2026, 3, 29, 0, 59), durationMinutes: 5, serverTimeZone: amsterdam
        )
        let after = try client().archiveURL(
            streamID: 1, start: utc(2026, 3, 29, 1, 0), durationMinutes: 5, serverTimeZone: amsterdam
        )
        #expect(before.path.contains("/2026-03-29:01-59/"))
        #expect(after.path.contains("/2026-03-29:03-00/"))
        // Die Lücke 02:xx kommt nie vor.
        let gap = try (0..<120).map { minute in
            try client().archiveURL(
                streamID: 1, start: utc(2026, 3, 29, 0, 0).addingTimeInterval(Double(minute) * 60),
                durationMinutes: 1, serverTimeZone: amsterdam
            ).path
        }
        #expect(!gap.contains { $0.contains("/2026-03-29:02-") })
    }

    @Test("Herbst: doppelte Stunde trägt für beide Durchgänge dieselbe Zeichenkette (dokumentierte Regel)")
    func autumnTransition() throws {
        // 2026-10-25: 00:30 UTC = 02:30 Sommerzeit, 01:30 UTC = 02:30 Winterzeit.
        let first = try client().archiveURL(
            streamID: 1, start: utc(2026, 10, 25, 0, 30), durationMinutes: 5, serverTimeZone: amsterdam
        )
        let second = try client().archiveURL(
            streamID: 1, start: utc(2026, 10, 25, 1, 30), durationMinutes: 5, serverTimeZone: amsterdam
        )
        #expect(first.path.contains("/2026-10-25:02-30/"))
        #expect(second.path == first.path)
        // Danach geht die Wanduhr normal weiter.
        let later = try client().archiveURL(
            streamID: 1, start: utc(2026, 10, 25, 2, 0), durationMinutes: 5, serverTimeZone: amsterdam
        )
        #expect(later.path.contains("/2026-10-25:03-00/"))
    }

    @Test("Zugangsdaten mit Schrägstrich, Leerzeichen und Sonderzeichen werden je Segment kodiert")
    func credentialsAreEncoded() throws {
        let url = try client(user: "de/mo x", pass: "p/a ss?#%&+").archiveURL(
            streamID: 9, start: utc(2026, 1, 15, 12, 0), durationMinutes: 3, serverTimeZone: amsterdam
        )
        let live = try client(user: "de/mo x", pass: "p/a ss?#%&+").streamURL(streamID: 9, kind: .live, ext: "ts")
        // Gleiche Kodierung wie `streamURL`: dieselben kodierten Segmente erscheinen im Pfad.
        let encodedUser = "de%2Fmo%20x"
        #expect(url.absoluteString.contains("/timeshift/\(encodedUser)/"))
        #expect(live.absoluteString.contains("/live/\(encodedUser)/"))
        let userAndPass = live.absoluteString.components(separatedBy: "/live/")[1]
            .components(separatedBy: "/9.ts")[0]
        #expect(url.absoluteString.contains("/timeshift/\(userAndPass)/3/2026-01-15:13-00/9.ts"))
        // Genau sechs Pfadsegmente: timeshift, user, pass, minuten, zeit, id.
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)!.percentEncodedPath
            .split(separator: "/").count == 6)
    }

    @Test("Keine positive Dauer ist ein Fehler")
    func nonPositiveDurationThrows() {
        #expect(throws: XtreamError.self) {
            try client().archiveURL(
                streamID: 1, start: utc(2026, 1, 1, 0, 0), durationMinutes: 0, serverTimeZone: amsterdam
            )
        }
    }

    @Test("Serverzeitzone: vorhanden wird gelesen")
    func timezoneDecodedWhenPresent() throws {
        let json = #"{"server_info":{"url":"h","port":"80","timezone":"Europe/Amsterdam"}}"#
        let response = try JSONDecoder().decode(XtreamAuthResponse.self, from: Data(json.utf8))
        #expect(response.serverInfo?.timezone == "Europe/Amsterdam")
    }

    @Test("Serverzeitzone: fehlend bleibt nil, bestehende Antworten dekodieren weiter")
    func timezoneNilWhenMissing() throws {
        let json = #"{"user_info":{"auth":1},"server_info":{"url":"h","port":80,"https_port":"443","server_protocol":"http"}}"#
        let response = try JSONDecoder().decode(XtreamAuthResponse.self, from: Data(json.utf8))
        #expect(response.serverInfo?.timezone == nil)
        #expect(response.serverInfo?.port == 80)
        #expect(response.serverInfo?.httpsPort == 443)
    }
}
