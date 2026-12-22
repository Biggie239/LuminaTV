import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Vorauflösung als Skript (B-676 PR B).
///
/// **Sie zeichnet die angefragten Adressen und die gesendeten Kopfzeilen auf**, weil beides
/// Prüfgegenstand ist: Die Kette darf den Hop-Deckel nicht überschreiten, und ohne die
/// Client-Kennung wäre die Auskunft wertlos — der Anbieter antwortet dann mit 401 (B-654).
actor RedirectProbeFake: DownloadRedirectProbing {
    private var answers: [DownloadRedirectProbe] = []
    private var defaultAnswer: DownloadRedirectProbe?
    private(set) var probedURLs: [URL] = []
    private(set) var sentHeaders: [[String: String]] = []

    /// Die Antworten in der Reihenfolge der Sprünge. Ist die Liste erschöpft, gilt `defaultAnswer`
    /// — oder `nil`, was „keine verwertbare Antwort" bedeutet.
    func setAnswers(_ value: [DownloadRedirectProbe], fallback: DownloadRedirectProbe? = nil) {
        answers = value
        defaultAnswer = fallback
    }

    func probe(
        url: URL, headers: [String: String], timeout: TimeInterval
    ) async -> DownloadRedirectProbe? {
        probedURLs.append(url)
        sentHeaders.append(headers)
        guard !answers.isEmpty else { return defaultAnswer }
        return answers.removeFirst()
    }
}

/// Die Adress-Synthese als Skript.
///
/// Sie liefert, was das Netz liefern würde — ohne Netz. Die echte Fassung ist in
/// `DownloadNAT64SynthesizerTests` für sich geprüft; hier geht es um den Weg drumherum.
actor AddressSynthesizerFake: DownloadAddressSynthesizing {
    private var result: String?
    /// **Vorgabe `false`** (B-719 PR 1): Die meiste vorhandene Testsuite handelt von Mechanik, die
    /// mit Heilung nichts zu tun hat, und erwartet einen einfachen rohen Start ohne jede
    /// Anbieteranfrage — genau das Verhalten von vor diesem Umbau. Ein Test, der den Heilweg
    /// wirklich prüfen will, stellt `true` explizit.
    private var nat64Capable = false
    private var duringCall: (@Sendable () async -> Void)?
    private(set) var requestedLiterals: [String] = []
    /// Wie oft die Fähigkeitsprüfung wirklich gefragt hat — der Beleg für „einmal je Epoche" bzw.
    /// „null Anbieter-Anfragen" (B-719 PR 1, Test 5).
    private(set) var capabilityQueries = 0

    func setResult(_ value: String?) { result = value }

    /// Stellt, ob dieses Netz laut Fähigkeitsprüfung ein NAT64-Präfix anbietet (B-719 PR 1, ①).
    func setNAT64Capable(_ value: Bool) { nat64Capable = value }

    /// Ein Haken **mitten im Netzaufruf**.
    ///
    /// Ohne ihn gäbe es das Fenster im Test nicht, um das es geht: Die Übersetzung ist ein echter
    /// Aufruf von bis zu 15 Sekunden, und ein Netzwechsel darin ist kein Sonderfall, sondern der
    /// Anlass des ganzen Mechanismus.
    func setDuringCall(_ body: (@Sendable () async -> Void)?) { duringCall = body }

    func synthesizedIPv6(forIPv4Literal literal: String, timeout: TimeInterval) async -> String? {
        requestedLiterals.append(literal)
        if let duringCall { await duringCall() }
        return result
    }

    func offersNAT64Prefix(timeout: TimeInterval) async -> Bool {
        capabilityQueries += 1
        return nat64Capable
    }
}
