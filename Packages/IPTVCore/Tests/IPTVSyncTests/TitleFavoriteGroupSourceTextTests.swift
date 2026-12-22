import Testing
import Foundation

/// B-908 G1b (Plan §30.r.11 „Body“, Verbotsliste der Gruppenlesung): Quelltext-Wächter. Wer eine Datei oder einen Aufruf ergänzt, der die Zusagen der
/// Gruppenlesung verletzt, fällt hier durch und entscheidet bewusst.
@Suite struct TitleFavoriteGroupSourceTextTests {
    /// Wurzel des Repositories (…/Packages/IPTVCore/Tests/IPTVSyncTests/<Datei>).
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Packages/IPTVCore/Sources/\(relative)"), encoding: .utf8)
    }

    private func codeLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
            var line = String(raw)
            if let range = line.range(of: "//") { line = String(line[..<range.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
    }

    private func syncSources() throws -> [String: String] {
        let base = root.appendingPathComponent("Packages/IPTVCore/Sources/IPTVSync")
        var result: [String: String] = [:]
        for case let path as String in FileManager.default.enumerator(atPath: base.path) ?? .init() where path.hasSuffix(".swift") {
            result[path] = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
        }
        return result
    }

    /// Der Rumpf der Klammer (`groupClamp`) ist synchron: kein `async`, kein `await`, kein öffentlicher `async`-Leser darin.
    @Test func derKlammerRumpfIstSynchron() throws {
        let text = try source("IPTVSync/ChannelCacheRepository+TitleFavoriteGroup.swift")
        let start = try #require(text.range(of: "private func groupClamp("))
        let end = try #require(text.range(of: "private func groupStampsCurrent("))
        let body = codeLines(String(text[start.lowerBound..<end.lowerBound])).joined(separator: "\n")
        for forbidden in ["await ", "async ", "favoriteSeriesSnapshots(", "favoriteChannelSnapshots(", "favoriteTitleListing("] {
            #expect(!body.contains(forbidden), "im Rumpf der einen Klammer: \(forbidden)")
        }
        #expect(body.contains("favoriteSeriesRowsInClamp("), "der synchrone innere Serienleser")
    }

    /// Die Favoriten-Tabelle wird einmal erfasst (`favoriteListingRows`); die Gruppenlesung liest sie nicht über die Basisleser-Helfer ein
    /// zweites Mal und baut die Verzeichnis-Identitäten nicht noch einmal nach (`TitleListAnchors.directoryIdentities` ist der eine Leser).
    @Test func favoritenEinmalErfasstUndEinGemeinsamerVerzeichnisleser() throws {
        let text = codeLines(try source("IPTVSync/ChannelCacheRepository+TitleFavoriteGroup.swift")).joined(separator: "\n")
        for forbidden in ["orderedFavoriteKeys(", "orderedFavoriteSeriesKeys(", "directoryBlock("] {
            #expect(!text.contains(forbidden), "nicht in der Gruppenlesung: \(forbidden)")
        }
        #expect(text.contains("favoriteListingRows(") && text.contains("TitleListAnchors.directoryIdentities("))
    }

    /// Prüfnähte erreichen die Gruppenlesung nur in Debug-Builds: Jede Verwendung von `seams.` und der Probe-Haken steht in einem `#if DEBUG`.
    @Test func pruefnaehteNurUnterDebug() throws {
        let text = try source("IPTVSync/ChannelCacheRepository+TitleFavoriteGroup.swift")
        var depth = 0
        var outside: [String] = []
        for line in codeLines(text) {
            if line.hasPrefix("#if DEBUG") { depth += 1; continue }
            if line.hasPrefix("#endif") { depth = max(0, depth - 1); continue }
            if depth == 0, line.contains("seams.") || line.contains("Probe.current") { outside.append(line) }
        }
        #expect(outside.isEmpty, "außerhalb von DEBUG: \(outside)")
    }

    /// `orEmpty` entfällt: ein Fehler eines Teils ist kein leerer Teil, sondern ein Gruppenfehler (E46).
    @Test func keinOrEmptyImPaket() throws {
        for (path, text) in try syncSources() {
            #expect(!codeLines(text).contains { $0.contains("orEmpty") }, "\(path)")
        }
    }

    /// Kein Kennungsprädikat auf `FavoriteChannel` (F-11): Die Kandidaten sind alle Zeilen der Quelle und Art, die Zurechnung ist die Regel.
    @Test func keinKennungspraedikatAufFavoriteChannelInDerGruppenlesung() throws {
        for file in [
            "IPTVSync/ChannelCacheRepository+TitleFavoriteGroup.swift", "IPTVSync/TitleFavoriteGroup.swift",
            "IPTVSync/TitleFavoriteGoneListing.swift", "IPTVSync/ChannelCacheRepository+FavoriteTitleListing.swift"
        ] {
            let lines = codeLines(try source(file))
            #expect(!lines.contains { $0.contains("$0.titleKey") }, "\(file)")
            #expect(!lines.contains { $0.contains("Predicate<FavoriteChannel>") && $0.contains("titleKey") }, "\(file)")
        }
    }

    /// Der Wecker des Schreib-Tors steht nur in einer Datei, die ganz unter `#if DEBUG` liegt; kein Release-Quelltext bindet ihn.
    @Test func weckerNurUnterDebug() throws {
        let debugFile = try source("IPTVModels/TitleGroupingReleaseGate+Debug.swift")
        let lines = codeLines(debugFile)
        #expect(lines.first == "#if DEBUG" && lines.last == "#endif", "die ganze Datei unter DEBUG")
        #expect(lines.filter { $0.hasPrefix("#if") }.count == 1, "keine zweite Bedingung, die den Wecker herauslöst")
        let base = root.appendingPathComponent("Packages/IPTVCore/Sources")
        for case let path as String in FileManager.default.enumerator(atPath: base.path) ?? .init()
        where path.hasSuffix(".swift") && !path.hasSuffix("TitleGroupingReleaseGate+Debug.swift") {
            let text = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            #expect(!text.contains("debugWriteWake") && !text.contains("DebugWriteWake"), "Release-Quelltext bindet den Wecker nicht: \(path)")
        }
    }

    /// Auch der Stream-Ankerleser und der Verzeichnisleser in `TitleListAnchors` rufen ihren Test-Haken nur in Debug-Builds (die Zusage „Prüfnähte
    /// nur DEBUG“ gilt für die ganze Lesekette der Gruppenlesung).
    @Test func ankerLeserRuftDenHakenNurUnterDebug() throws {
        var depth = 0
        var outside: [String] = []
        for line in codeLines(try source("IPTVSync/TitleListAnchors.swift")) {
            if line.hasPrefix("#if DEBUG") { depth += 1; continue }
            if line.hasPrefix("#endif") { depth = max(0, depth - 1); continue }
            if depth == 0, line.contains("Probe.current?.read?()") { outside.append(line) }
        }
        #expect(outside.isEmpty, "außerhalb von DEBUG: \(outside)")
    }
}
