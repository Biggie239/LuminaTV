import Testing
import Foundation

/// B-908 P5b-2a (Plan §29.17.7, §29.21.6, §29.21.8): Quelltext-Wächter für den Titel-Favoriten. Wer eine Datei oder
/// einen Aufruf ergänzt, der die Zusagen verletzt, fällt hier durch und entscheidet bewusst.
@Suite struct TitleFavoriteSourceTextTests {
    /// Wurzel des Repositories (…/Packages/IPTVCore/Tests/IPTVSyncTests/<Datei>).
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func productionFiles() throws -> [String: String] {
        var result: [String: String] = [:]
        for folder in ["Packages/IPTVCore/Sources", "Apple"] {
            let base = root.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            for case let path as String in walker where path.hasSuffix(".swift") && !path.contains("HostedTests") {
                result["\(folder)/\(path)"] = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            }
        }
        return result
    }

    private func source(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Packages/IPTVCore/Sources/IPTVSync/\(relative)"), encoding: .utf8)
    }

    /// Codezeilen ohne reine Kommentarzeilen und ohne Zeilenkommentare.
    private func codeLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
            var line = String(raw)
            if let range = line.range(of: "//") { line = String(line[..<range.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
    }

    // MARK: - TB-F2

    @Test func tbF2DieAnkerfelderDerFavoritenWerdenNurInDerMigrationZugewiesen() throws {
        let files = try productionFiles()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let pattern = /([A-Za-z_][A-Za-z0-9_.]*)\.(channelStreamID|seriesKey|seriesGroupTitle|kindRawValue|migratedFromStreamID|sourceID|kind)\s*=[^=]/
        var writers: [String] = []
        for (path, text) in files where text.contains("FavoriteChannel") {
            let assigns = codeLines(text).contains { line in line.matches(of: pattern).contains { $0.1 != "self" } }
            if assigns { writers.append(path) }
        }
        #expect(writers.sorted() == ["Packages/IPTVCore/Sources/IPTVSync/FavoriteEpisodeMigration.swift"],
                "Ankerfelder von FavoriteChannel schreibt nur die Migration (der Initialisierer weist über `self.` zu)")
    }

    // MARK: - Eine Regel für Anzeige und Mutation

    @Test func dieMitgliedschaftHatKeinenZweitenVergleichImRepository() throws {
        let repository = try source("FavoriteRepository+Title.swift")
        #expect(repository.contains("TitleFavoriteMembership.members("), "das Repository ruft die gemeinsame Regel")
        for forbidden in ["TitleMembership.", "$0.titleKey", "row.titleKey", ".channelStreamID =="] {
            #expect(!codeLines(repository).contains { $0.contains(forbidden) }, "kein zweiter Vergleich von Kennungen oder Ankern: \(forbidden)")
        }
        let files = try productionFiles()
        let mixing = files.filter { $0.value.contains("FavoriteChannel") && $0.value.contains("TitleMembership.titleKey(") }.keys.sorted()
        #expect(mixing == ["Packages/IPTVCore/Sources/IPTVSync/TitleFavoriteMembership.swift"])
    }

    /// QT1 (B-908 P5b-3a): Auch für die Serien-Formen vergleicht das Repository weder Gruppe noch Kennung noch Anker selbst.
    /// Die Verzeichnis-Form (Gruppenfaltung, Serienschlüssel) liegt allein in der Regel und in `SeriesDirectoryRef`.
    @Test func qt1DasRepositoryVergleichtWederGruppeNochSerienschluesselNochKennung() throws {
        let code = codeLines(try source("FavoriteRepository+Title.swift"))
        for forbidden in ["foldedSeriesGroup(", ".seriesGroupTitle ==", "seriesGroupTitle ==", ".seriesKey ==", "seriesKey ==",
                          ".groupTitle ==", "TitleMembership"] {
            #expect(!code.contains { $0.contains(forbidden) }, "kein Gruppen-, Serienschlüssel- oder Kennungsvergleich im Repository: \(forbidden)")
        }
        // Die Ankerfelder der neuen Zeile weist nur der Initialisierer zu (TB-F2 hält das für alle Dateien fest).
        #expect(code.contains { $0.contains("FavoriteChannel(") })
    }

    // MARK: - Schreiberregeln aus #867

    @Test func derTitelFavoritHatGenauEinAwaitUndKeineUhrKeineVerteilungKeinStore() throws {
        let code = codeLines(try source("FavoriteRepository+Title.swift"))
        let awaits = code.filter { $0.contains("await ") }
        #expect(awaits.count == 1 && awaits[0].contains("withExclusiveAccess"),
                "Zwischen Schritt 1 und dem Speichern steht kein await; das einzige ist das Tor: \(awaits)")
        for forbidden in ["Task.yield", "Task {", "Task.detached", "DispatchQueue", "Thread.sleep", "usleep", "sleep(",
                          ".store(", "Date()", "ContinuousClock", "Duration", "timeout", "deadline"] {
            #expect(!code.contains { $0.contains(forbidden) }, "verboten im Titel-Favoriten: \(forbidden)")
        }
        #expect(code.filter { $0.contains("saveUnlessResetting()") }.count == 1, "genau ein Speichern")
    }

    @Test func derAbschnittEnthaeltNurAnnehmenGateAendernUndDasEineSpeichern() throws {
        let text = try source("FavoriteRepository+Title.swift")
        let begin = try #require(text.range(of: "// BEGIN-ABSCHNITT"))
        let end = try #require(text.range(of: "// END-ABSCHNITT"))
        let section = codeLines(String(text[begin.upperBound..<end.lowerBound]))
        #expect(section.first?.contains("ticket.rounds.accept(ticket.round)") == true, "erste Anweisung: Runde annehmen")
        for forbidden in ["fetch", "await", "requireSourceExists", ".reading", "store", "Task", "members(", "readDeck", "FetchDescriptor",
                          "favoriteRows", "matches", "rows(", "ModelContext(", "Descriptor", "TitleFavoriteMembership"] {
            #expect(!section.contains { $0.contains(forbidden) }, "keine Lesung, kein Warten, kein Rückruf im Abschnitt: \(forbidden)")
        }
        #expect(section.filter { $0.contains("saveUnlessResetting()") }.count == 1)
    }

    /// Der Quelltext ohne Kommentare (Zeilen-, Doc- und Blockkommentare), zusammenhängend.
    private func strippedCode(_ text: String) -> String {
        var cleaned = text
        while let start = cleaned.range(of: "/*"), let end = cleaned.range(of: "*/", range: start.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return codeLines(cleaned).joined(separator: "\n")
    }

    /// Der Inhalt der Klammer `{ … }`, die nach `marker` zuerst öffnet (ohne die äußeren Klammern).
    private func braceBody(after marker: String, in code: String) -> String? {
        guard let start = code.range(of: marker), let open = code[start.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var index = open
        while index < code.endIndex {
            if code[index] == "{" { depth += 1 }
            if code[index] == "}" {
                depth -= 1
                if depth == 0 { return String(code[code.index(after: open)..<index]) }
            }
            index = code.index(after: index)
        }
        return nil
    }

    /// Prüft die **tatsächliche** Verschachtelung im ausführbaren Code: `performOrderedMutation` steht
    /// lexikalisch **innerhalb** der Closure von `performGuardedWrite`, die Annahme innerhalb von `performOrderedMutation`.
    @Test func dieReihenfolgeDerAnmeldungenIstResetAussenKisteInnen() throws {
        let code = strippedCode(try source("FavoriteRepository+Title.swift"))
        let body = try #require(braceBody(after: "func writeTitleFavorite(", in: code), "Funktionskörper nicht gefunden")
        let outer = try #require(braceBody(after: "performGuardedWrite(sinceEpoch: ticket.resetEpoch)", in: body),
                                 "Reset-Anmeldung muss eine Closure öffnen")
        let inner = try #require(braceBody(after: "performOrderedMutation(at: ticket.lockRevision)", in: outer),
                                 "Kisten-Anmeldung steht nicht innerhalb der Reset-Anmeldung")
        #expect(inner.contains("ticket.rounds.accept(ticket.round)"), "die Annahme steht innerhalb der Kisten-Anmeldung")
        let outerWithoutInner = outer.replacingOccurrences(of: inner, with: "")
        #expect(!outerWithoutInner.contains("accept("), "die Annahme steht nicht außerhalb der Kisten-Anmeldung")
        #expect(!body.replacingOccurrences(of: outer, with: "").contains("performOrderedMutation"),
                "die Kisten-Anmeldung kommt nur innerhalb der Reset-Anmeldung vor")
    }

    @Test func derTitelFavoritProtokolliertNichts() throws {
        for file in ["FavoriteRepository+Title.swift", "TitleFavoriteMembership.swift", "TitleFavoriteRounds.swift", "TitleFavoriteTicket.swift"] {
            let code = codeLines(try source(file))
            for forbidden in ["logQuietFailure", "Log.", "Logger", "print(", "os_log", "NSLog", "debugPrint"] {
                #expect(!code.contains { $0.contains(forbidden) }, "\(file): keine Protokollzeile mit Titeln, Kennungen oder Ankern (\(forbidden))")
            }
        }
    }

    // MARK: - P6-7a: Stern einer entfernten Fassung (GF13)

    /// Die Menge der entfernten Anker entsteht nur im Leser: außer `.none` kein Initialisierer außerhalb von
    /// `TitleFavoriteGone.swift`, und der eine Initialisierer ist `fileprivate` (Schutz unter Sperre, Plan §30.q.1 Grundsatz 4).
    @Test func gf13DieMengeDerEntferntenAnkerHatKeinenInitialisiererAusserhalbDesLesers() throws {
        let files = try productionFiles()
        let makers = files.filter { codeLines($0.value).contains { $0.contains("TitleFavoriteGone(") } }.keys.sorted()
        #expect(makers == ["Packages/IPTVCore/Sources/IPTVSync/TitleFavoriteGone.swift"], "\(makers)")
        let inits = codeLines(try source("TitleFavoriteGone.swift")).filter { $0.contains("init(") }
        #expect(inits.count == 1 && inits[0].hasPrefix("fileprivate init("), "genau ein Initialisierer, fileprivate: \(inits)")
    }

    /// Es gibt **eine** Zurechnungsregel: Die Leser der entfernten Anker vergleichen nie selbst eine Kennung, und kein Prädikat
    /// auf Favoritenzeilen trägt eine Kennung (Kandidaten sind alle Zeilen von Quelle und Art, die Regel wählt).
    @Test func gf13bKeinZweiterKennungsvergleichUndKeinKennungspraedikatAufFavoritenzeilen() throws {
        let gone = try source("TitleFavoriteGone.swift")
        #expect(gone.contains("TitleFavoriteMembership.storedKeyClaimsGone("), "der Leser ruft die Regel")
        #expect(gone.contains("TitleFavoriteMembership.anchor(of:"), "die Ankerform steht in der Regel-Datei")
        let rowKeyLines = codeLines(gone).filter { $0.contains("row.titleKey") }
        #expect(!rowKeyLines.isEmpty && rowKeyLines.allSatisfy { $0.contains("storedKeyClaimsGone(") }, "\(rowKeyLines)")
        for file in ["TitleFavoriteGone.swift", "ChannelCacheRepository+TitleFavoriteGone.swift", "FavoriteRepository+Title.swift"] {
            let code = strippedCode(try source(file))
            var rest = Substring(code)
            var predicates = 0
            while let range = rest.range(of: "#Predicate") {
                let body = braceBody(after: "#Predicate", in: String(rest)) ?? ""
                #expect(!body.contains("titleKey"), "\(file): kein Kennungsprädikat: \(body)")
                predicates += 1
                rest = rest[range.upperBound...]
            }
            #expect(predicates >= 1 || file.contains("ChannelCacheRepository"), "\(file): Prädikate gefunden")
        }
        #expect(!codeLines(gone).contains { $0.contains("TitleMembership.titleKey(") }, "die Regel-Datei ist der einzige Ort")
    }
}
