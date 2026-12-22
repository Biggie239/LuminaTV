import Foundation
import Testing
@testable import IPTVKeyVending

/// Die Hinweis-Regel (B-794, B-822): ein Ergebnis **ohne** den Ausweg „eigenen Schlüssel hinterlegen" —
/// und Hinweistexte, die als
/// Schlüssel in beiden Sprachtabellen stehen. Der Wortlaut ist freigegeben (2026-10-15).
@Suite struct KeyVendingNoticeTests {
    private static let allReasons: [KeyVendingError?] = [
        nil, .blocked, .untrusted, .unsupported, .unavailable, .throttled,
    ]

    // MARK: - Die Entscheidung

    @Test("Ohne Halt gibt es nie einen Hinweis")
    func noHaltNeverMeansANotice() {
        #expect(KeyVendingNoticeRule.notice(for: nil, hasUsableKey: false) == nil)
        #expect(KeyVendingNoticeRule.notice(for: nil, hasUsableKey: true) == nil)
    }

    @Test(
        "Die drei endgültigen Zustände melden sich — aber nur ohne brauchbares Token",
        arguments: [
            (KeyVendingError.blocked, MetadataKeyVendingNotice.blocked),
            (KeyVendingError.untrusted, MetadataKeyVendingNotice.untrusted),
            (KeyVendingError.unsupported, MetadataKeyVendingNotice.unsupported),
        ]
    )
    func finalStatesReportThemselvesOnlyWithoutAUsableToken(reason: KeyVendingError, expected: MetadataKeyVendingNotice) {
        #expect(KeyVendingNoticeRule.notice(for: reason, hasUsableKey: false) == expected)
        #expect(
            KeyVendingNoticeRule.notice(for: reason, hasUsableKey: true) == nil,
            "Mit brauchbarem Token laeuft die App vollstaendig — eine Warnung waere Fehlalarm"
        )
    }

    @Test("Vorübergehende Zustände lösen nie einen Hinweis aus", arguments: [KeyVendingError.unavailable, .throttled])
    func temporaryStatesNeverWarn(reason: KeyVendingError) {
        #expect(KeyVendingNoticeRule.notice(for: reason, hasUsableKey: false) == nil)
        #expect(KeyVendingNoticeRule.notice(for: reason, hasUsableKey: true) == nil)
    }

    /// Die Entscheidung über das **ganze** Eingabe-Alphabet (sechs Halt-Zustände mal mit und ohne
    /// brauchbarem Token), gegen eine unabhängig hingeschriebene Erwartung. Ein Hinweis erscheint genau
    /// dann, wenn der Abhol-Weg endgültig aufgegeben hat **und** die App kein brauchbares Token hat.
    @Test func theDecisionHoldsOverTheWholeAlphabet() {
        let expected: [KeyVendingError: MetadataKeyVendingNotice] = [
            .blocked: .blocked, .untrusted: .untrusted, .unsupported: .unsupported,
        ]
        for reason in Self.allReasons {
            for usable in [false, true] {
                let notice = KeyVendingNoticeRule.notice(for: reason, hasUsableKey: usable)
                let wanted = usable ? nil : reason.flatMap { expected[$0] }
                #expect(notice == wanted, "\(String(describing: reason)) / \(usable)")
            }
        }
    }

    // MARK: - Die Texte (Wortlaut freigegeben 2026-10-15)

    @Test func everyNoticeHasItsOwnPlaceholderKey() {
        let keys = MetadataKeyVendingNotice.allCases.map(\.localizationKey)

        #expect(keys.count == 3)
        #expect(Set(keys).count == keys.count, "kein Schluessel doppelt")
        for key in keys {
            #expect(key.hasPrefix("keyVendingNotice.tmdb."), "Schluessel, kein deutscher Satz: \(key)")
        }
    }

    @Test func everyPlaceholderExistsInBothTablesWithAText() {
        let root = repositoryRoot()
        let german = loadTable(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "de")
        let english = loadTable(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "en")

        for notice in MetadataKeyVendingNotice.allCases {
            let key = notice.localizationKey
            #expect(german[key]?.isEmpty == false, "Fehlt im Catalog (de): \(key)")
            #expect(english[key]?.isEmpty == false, "Fehlt im Catalog (en): \(key)")
            #expect(german[key] != key, "de: der Schluessel selbst ist kein Text")
            #expect(english[key] != key, "en: der Schluessel selbst ist kein Text")
        }
    }

    /// Das Wesentliche an dieser Fassung: Der Text bietet **keinen** Ausweg an (F3). Der Nutzer hat nichts
    /// zu hinterlegen, und die frühen TMDB-Sätze („…ein eigener TMDB-Schlüssel hilft sofort") wären falsch.
    @Test func noPlaceholderTextOffersAnOwnKeyOrMentionsTMDB() {
        let root = repositoryRoot()
        let tables = [
            ("de", loadTable(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "de"),
             ["eigenen Schlüssel", "eigener Schlüssel", "hinterleg", "TMDB"]),
            ("en", loadTable(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "en"),
             ["own key", "your own", "add your", "TMDB"]),
        ]

        for (language, table, forbidden) in tables {
            for notice in MetadataKeyVendingNotice.allCases {
                let text = table[notice.localizationKey] ?? ""
                for fragment in forbidden {
                    #expect(
                        !text.localizedCaseInsensitiveContains(fragment),
                        "\(language) \(notice.localizationKey): bietet einen Ausweg an (\(fragment)): \(text)"
                    )
                }
            }
        }
    }

    // MARK: - Hilfsfunktionen

    /// `#filePath` liegt unter `Packages/IPTVCore/Tests/IPTVKeyVendingTests/<Datei>.swift` — fünf Ebenen
    /// hoch zum Repo-Root (Muster aus `EPGOriginStatusTests`).
    private func repositoryRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    /// Liest eine Sprache aus dem String Catalog.
    private func loadTable(_ url: URL, language: String) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = catalog["strings"] as? [String: [String: Any]] else {
            Issue.record("Konnte den String Catalog nicht lesen: \(url.path)")
            return [:]
        }
        return strings.compactMapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: [String: String]]]
            return localizations?[language]?["stringUnit"]?["value"]
        }
    }
}
