import Testing
import Foundation
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-1 (Plan §31.2 Grundsatz 6, E43): Wächter des eigenen Nachstempel-Tors.
@Suite("Nachstempel-Tor (B-908 P7-3a-1)") struct TitleStampingReleaseGateTests {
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

    /// Wächter: Das Nachstempel-Tor ist seit P7-6 offen (E43, nach dem Mischtest G3). Bis P7-6 hielt
    /// `dasNachstempelTorBleibtZu` das Gegenteil fest. Rückweg: `false` und diesen Test umstellen, dann neuen Build ausliefern (Rollout-Liste).
    @Test func dasNachstempelTorIstOffen() {
        #expect(TitleStampingReleaseGate.buildIsOpen == true)
    }

    @Test func dieTestNahtGehtVorUndOhneNahtGiltDerBuildWert() {
        TitleStampingReleaseGate.$testOverride.withValue(true) { #expect(TitleStampingReleaseGate.isOpen) }
        TitleStampingReleaseGate.$testOverride.withValue(false) { #expect(!TitleStampingReleaseGate.isOpen) }
        // Ohne Startargument ist der Debug-Öffner nicht gesetzt: es gilt der Build-Wert.
        #expect(TitleStampingReleaseGate.isOpen == TitleStampingReleaseGate.buildIsOpen)
    }

    #if DEBUG
    @Test func derDebugOeffnerOeffnetNurMitBewiesenemNachweisUndNeinGiltImmer() {
        typealias Gate = TitleStampingReleaseGate
        #expect(Gate.resolveDebug(raw: nil, evidenceProven: true) == nil, "ohne Startargument nichts")
        #expect(Gate.resolveDebug(raw: true, evidenceProven: true) == true)
        #expect(Gate.resolveDebug(raw: true, evidenceProven: false) == nil, "ohne Nachweis zu")
        #expect(Gate.resolveDebug(raw: false, evidenceProven: true) == false)
        #expect(Gate.resolveDebug(raw: false, evidenceProven: false) == false, "Nein gilt immer")
    }
    #endif

    /// Die Quelltextdateien des Nachstempelns.
    private static let stampingFiles = [
        "TitleStamping.swift", "TitleStamping+Commit.swift", "TitleStamping+Probe.swift", "TitleStamping+M3U.swift",
        "TitleStamping+Run.swift", "TitleStamping+Xtream.swift", "TitleStamping+Key.swift"
    ]

    private func stampingCode() throws -> String {
        try Self.stampingFiles.map {
            try String(contentsOf: root.appendingPathComponent("Packages/IPTVCore/Sources/IPTVSync/\($0)"), encoding: .utf8)
        }.joined(separator: "\n")
    }

    /// P7-3a-1 öffnet nichts: Außer dem Nachstempel-Akteur selbst baut und ruft ihn nur der Koordinator (P7-3b-2), und seine
    /// Naht bindet kein Produktionscode.
    @Test func niemandRuftDasNachstempelnUndKeinProduktionscodeBindetDieNaht() throws {
        let files = try productionFiles()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let own = Set(Self.stampingFiles.map { "Packages/IPTVCore/Sources/IPTVSync/\($0)" })
        let callers = files.filter { !own.contains($0.key) && $0.value.contains("TitleStamping(") }.keys.sorted()
        #expect(callers == ["Packages/IPTVCore/Sources/IPTVSync/SeriesDirectoryHealCoordinator.swift"], "\(callers)")
        let binders = files.filter { $0.value.contains("TitleStampingReleaseGate.$testOverride") }.keys.sorted()
        #expect(binders.isEmpty, "\(binders)")
    }

    /// G-6: Keine Protokollzeile im Nachstempeln (Titel, Kennungen, Gruppen, Nummern gehören nicht ins Protokoll).
    @Test func dasNachstempelnProtokolliertNichts() throws {
        let code = try stampingCode()
        for forbidden in ["Logger", "os_log", "print(", "NSLog", "logQuietFailure"] {
            #expect(!code.contains(forbidden), "\(forbidden) gehört nicht in das Nachstempeln")
        }
    }

    /// NS25 (Quelltext): Der Stapel liest nur über den frischen `ModelContext(modelContainer)`, nie über den Kontext des Aktors
    /// (`modelContext`), der Zeilen früherer Läufe halten kann.
    @Test func derStapelNutztNieDenKontextDesAktors() throws {
        let code = try stampingCode()
        #expect(!code.contains("modelContext"), "nur ModelContext(modelContainer) je Stapel und Plan")
        #expect(code.contains("ModelContext(modelContainer)"))
    }

    /// G-6, indirekter Weg: Der gemeinsame Belegpfad protokolliert bei ausgeschöpften Wiederholungen nur einen festen Fehlertyp
    /// und die Versuchszahl, nie Titel, Quellen- oder Streamkennungen.
    @Test func derGemeinsameBelegpfadProtokolliertNurTypUndVersuchszahl() throws {
        let code = try String(
            contentsOf: root.appendingPathComponent("Packages/IPTVCore/Sources/IPTVSync/ChannelFetch+Generation.swift"), encoding: .utf8)
        let marker = "catalog-read-failed type=inconsistentRead attempts="
        let range = try #require(code.range(of: marker))
        let call = String(code[range.lowerBound...].prefix(120))
        #expect(call.contains("\\(maxReadAttempts"))
        for forbidden in ["streamID", "titleKey", "title", "sourceID", "name"] {
            #expect(!call.contains(forbidden), "\(forbidden) im Protokoll des Belegpfads")
        }
    }
}
