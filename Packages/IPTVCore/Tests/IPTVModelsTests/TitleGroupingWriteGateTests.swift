import Testing
import Foundation
@testable import IPTVModels

/// B-908 P5c (Plan §29.2, §29.15 A1): Wächter des Debug-Schreib-Öffners.
/// Die Suite läuft seriell: Der Öffner ist ein Zustand im Prozess.
@Suite(.serialized) struct TitleGroupingWriteGateTests {
    /// Wurzel des Repositories (…/Packages/IPTVCore/Tests/IPTVModelsTests/<Datei>).
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Wächter: Das Build-Gate ist seit P7-5b offen (FS1). Rückweg: `false` und beide Erwartungen hier umstellen; Rollout-Liste zu B-908 beachten.
    /// Lese- und Schreib-Tor folgen ohne Naht und ohne Debug-Öffner dem Build-Wert. Das Nachstempel-Tor ist davon unberührt.
    @Test func dasBuildGateIstOffen() {
        #expect(TitleGroupingReleaseGate.buildIsOpen == true)
        #expect(TitleGroupingReleaseGate.isOpenWithoutDebug, "ohne Naht und Debug-Glied folgt das Tor dem Build-Wert")
    }

    // MARK: Debug-Glied
    //
    // P7-5a: Ohne Naht und ohne Debug-Wert gilt der Build-Wert. Diese Wächter erwarten ihn
    // (`erwartet = Naht ?? Debug ?? buildIsOpen`), statt „zu“ fest vorauszusetzen; sie laufen so mit beiden Werten.
    // Jeder Ast der Rangfolge hat einen Fall, dessen erwarteter Wert vom Build-Wert **und** vom darunterliegenden Ast
    // abweicht (`!build`): Ein falsch geordneter oder fälschlich akzeptierter Wert wird mit `false` wie mit `true` rot.

    private var build: Bool { TitleGroupingReleaseGate.buildIsOpen }

    #if DEBUG
    private func withDebug<T>(_ value: Bool?, evidence: Bool? = true, _ body: () throws -> T) rethrows -> T {
        let previous = TitleGroupingReleaseGate.debugWriteRawValue
        defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
        TitleGroupingReleaseGate.setDebugWriteOverride(value)
        return try TitleGroupingReleaseGate.$evidenceOverride.withValue(evidence, operation: body)
    }

    @Test func derDebugOeffnerOeffnetNurMitUmgebungsnachweis() {
        // Wirksamer Debug-Wert, unabhängig vom Build-Wert: Ja zählt nur mit Nachweis, Nein immer, ungesetzt bleibt nil.
        withDebug(true, evidence: true) { #expect(TitleGroupingReleaseGate.debugWriteSnapshot.value == true) }
        withDebug(true, evidence: false) { #expect(TitleGroupingReleaseGate.debugWriteSnapshot.value == nil, "Ja ohne Nachweis wirkt nie") }
        withDebug(false, evidence: false) { #expect(TitleGroupingReleaseGate.debugWriteSnapshot.value == false, "Nein gilt immer") }
        withDebug(nil, evidence: true) { #expect(TitleGroupingReleaseGate.debugWriteSnapshot.value == nil) }
        // Das Tor: Debug-Wert `!build` mit Nachweis gewinnt gegen den Build-Wert; ohne Nachweis ist er nie offen (Ja ignoriert,
        // Nein schließt); ohne Schlüssel gilt der Build-Wert; ein Nein schließt auch bei offenem Build-Wert.
        withDebug(!build, evidence: true) { #expect(TitleGroupingReleaseGate.isOpen == !build, "Debug vor Build") }
        withDebug(!build, evidence: false) { #expect(!TitleGroupingReleaseGate.isOpen, "ohne Nachweis nie offen") }
        withDebug(nil, evidence: true) { #expect(TitleGroupingReleaseGate.isOpen == build, "ohne Schlüssel: Build-Wert") }
        withDebug(false, evidence: true) { #expect(!TitleGroupingReleaseGate.isOpen) }
    }

    /// Ohne Prüfnaht entscheidet der echte Nachweis. Der Testprozess läuft im Simulator oder unsigniert, dort ist er zu.
    @Test func ohneNahtGiltDerEchteNachweisUndDerSimulatorIstZu() {
        let previous = TitleGroupingReleaseGate.debugWriteRawValue
        defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
        TitleGroupingReleaseGate.setDebugWriteOverride(!build)
        #expect(!CloudKitSigningEvidence.currentIsDevelopment)
        #expect(TitleGroupingReleaseGate.debugWriteSnapshot.value == (build ? false : nil), "ohne Nachweis wirkt nur ein Nein")
        #expect(!TitleGroupingReleaseGate.isOpen, "ohne Nachweis nie offen, bei beiden Build-Werten")
    }

    @Test func dieTestNahtGehtVorDemDebugGlied() {
        // Debug und Build stimmen überein (`build`), die Naht widerspricht beiden: nur eine Naht vor beiden liefert `!build`.
        withDebug(build) {
            TitleGroupingReleaseGate.$testOverride.withValue(!build) { #expect(TitleGroupingReleaseGate.isOpen == !build) }
        }
    }

    /// K9: Der Lese-Öffner öffnet das Lesen, aber nie das Schreiben.
    @Test func derLeseOeffnerOeffnetDasSchreibenNie() {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(!build)
        withDebug(nil) {
            #expect(TitleGroupingReadGate.isOpen == !build, "der Lese-Öffner wirkt auf das Lesen")
            #expect(TitleGroupingReleaseGate.isOpen == build, "der Lese-Öffner ändert das Schreib-Tor nicht")
            let row = WatchProgress(streamID: "1", sourceID: UUID(), kind: .vod, positionSeconds: 10)
            #expect(SyncedTitleFields.fill(row, titleKey: "t:1") == build)
            #expect(row.titleKey == (build ? "t:1" : nil))
        }
    }

    /// E2: Der Schreib-Öffner öffnet nur das Schreiben, das Lese-Tor bleibt beim Lese-Schlüssel.
    @Test func derSchreibOeffnerOeffnetDasLesenNicht() {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(nil)
        withDebug(!build) {
            #expect(TitleGroupingReleaseGate.isOpen == !build, "Schreib-Öffner wirkt auf das Schreiben")
            #expect(TitleGroupingReadGate.isOpen == build, "Lesen bleibt beim Build-Wert, auch bei ungesetztem Lese-Schlüssel")
            #expect(TitleGroupingReadGate.snapshot.isOpen == build)
        }
    }

    @Test func derSchreibOeffnerFuelltDenTrichterNurMitNachweis() {
        // Debug-Wert `!build`: ohne Nachweis wird nie gefüllt (Ja ignoriert, Nein schließt), mit Nachweis gewinnt er gegen den Build-Wert.
        let withoutEvidence = WatchProgress(streamID: "1", sourceID: UUID(), kind: .vod, positionSeconds: 10)
        withDebug(!build, evidence: false) { #expect(!SyncedTitleFields.fill(withoutEvidence, titleKey: "t:1")) }
        #expect(withoutEvidence.titleKey == nil, "ohne Nachweis nie gefüllt")
        let withEvidence = WatchProgress(streamID: "2", sourceID: UUID(), kind: .vod, positionSeconds: 10)
        withDebug(!build, evidence: true) { #expect(SyncedTitleFields.fill(withEvidence, titleKey: "t:1") == !build) }
        #expect(withEvidence.titleKey == (build ? nil : "t:1"))
    }

    @Test func dieGenerationSteigtBeiJederAenderungUndLiestKeineFremdeDefaultsAenderung() {
        withDebug(nil) {
            let start = TitleGroupingReleaseGate.generation
            #expect(TitleGroupingReleaseGate.generation == start, "ohne Wechsel bleibt sie stehen")
            TitleGroupingReleaseGate.setDebugWriteOverride(true)
            let open = TitleGroupingReleaseGate.generation
            #expect(open > start)
            #expect(TitleGroupingReleaseGate.snapshot.generation == open, "Tor und Generation aus einer Lesung")
            TitleGroupingReleaseGate.setDebugWriteOverride(false)
            #expect(TitleGroupingReleaseGate.generation > open)
            // Eine Änderung der Defaults im laufenden Prozess wirkt nicht und zählt nicht.
            let before = TitleGroupingReleaseGate.generation
            UserDefaults.standard.set(true, forKey: TitleGroupingReleaseGate.debugWriteKey)
            defer { UserDefaults.standard.removeObject(forKey: TitleGroupingReleaseGate.debugWriteKey) }
            #expect(TitleGroupingReleaseGate.generation == before)
            #expect(TitleGroupingReleaseGate.debugWriteRawValue == false)
        }
    }

    @Test func dieGenerationDesSchreibOeffnersIstNichtDieDesLeseOeffners() {
        let before = TitleGroupingReadGate.generation
        withDebug(true) { }
        #expect(TitleGroupingReadGate.generation == before)
    }
    #else
    /// Release: Ein gesetzter Schlüssel (und damit Startargument) wirkt nicht; das Tor folgt allein dem Build-Wert.
    @Test func imReleaseBuildOeffnetKeinSchluesselDasSchreiben() {
        UserDefaults.standard.set(true, forKey: "debugTitleGroupingWriteGate")
        defer { UserDefaults.standard.removeObject(forKey: "debugTitleGroupingWriteGate") }
        #expect(TitleGroupingReleaseGate.isOpen == TitleGroupingReleaseGate.buildIsOpen)
        #expect(TitleGroupingReleaseGate.generation == 0)
    }
    #endif

    // MARK: Quelltext

    private func productionFiles() throws -> [String: String] {
        var result: [String: String] = [:]
        for folder in ["Packages/IPTVCore/Sources", "Apple"] {
            let base = root.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            for case let path as String in walker where path.hasSuffix(".swift") {
                let parts = path.split(separator: "/")
                if parts.contains(where: { $0.hasSuffix("Tests") }) { continue }
                result["\(folder)/\(path)"] = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            }
        }
        return result
    }

    private func code(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }
    }

    /// Kein Produktionsaufruf bindet eine Testnaht oder den Debug-Schreibweg; Debug-Teile sind nur unter `#if DEBUG` übersetzt;
    /// das Lese-Tor liest den Schreib-Schlüssel nicht (E2).
    @Test func keinProduktionscodeBindetEineTestNahtOderDenDebugSchreibweg() throws {
        let files = try productionFiles()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let gates = "Packages/IPTVCore/Sources/IPTVModels/"
        let allowed = [gates + "SyncedTitleFields.swift", gates + "TitleGroupingReleaseGate+Debug.swift"]
        for (path, text) in files {
            let lines = code(text)
            #expect(!lines.contains { $0.contains("$testOverride") || $0.contains("$evidenceOverride") }, "Naht gebunden: \(path)")
            if !allowed.contains(path) {
                let debugWay = ["setDebugWriteOverride", "debugWriteSnapshot", "debugWriteRawValue", "debugWriteKey", "debugTitleGroupingWriteGate"]
                #expect(!lines.contains { line in debugWay.contains { line.contains($0) } }, "Debug-Weg: \(path)")
            }
        }
        // B-908 P6-7b-2: Die Säe-Naht des Prüfstands (`debugSeedTitleKey`) umgeht Trichter, Tor und Umgebungsnachweis. Einziger Aufrufer
        // ist der tvOS-Prüfstand; jede andere Datei, die den Namen nennt, macht den Wächter rot.
        let seedAllowed: Set = [gates + "FavoriteChannel+DebugSeed.swift", "Apple/tvOS/TVVersionHarness.swift"]
        for (path, text) in files where !seedAllowed.contains(path) {
            #expect(!code(text).contains { $0.contains("debugSeedTitleKey") }, "Säe-Naht außerhalb des Prüfstands: \(path)")
        }
        for name in ["TitleGroupingReleaseGate+Debug.swift", "CloudKitSigningEvidence.swift", "FavoriteChannel+DebugSeed.swift"] {
            let lines = code(try #require(files[gates + name]))
            #expect(lines.first == "#if DEBUG" && lines.last == "#endif", "\(name) nur unter #if DEBUG")
        }
        let gate = code(try #require(files[gates + "SyncedTitleFields.swift"]))
        let use = try #require(gate.firstIndex { $0.contains("debugWriteSnapshot") })
        #expect(gate[..<use].last { $0.hasPrefix("#if") || $0.hasPrefix("#endif") } == "#if DEBUG")
        let read = try #require(files[gates + "TitleGroupingReadGate.swift"])
        #expect(!read.contains("debugTitleGroupingWriteGate") && !code(read).contains { $0.contains("debugWrite") })
        #expect(code(read).contains { $0.contains("isOpenWithoutDebug") })
    }
}
