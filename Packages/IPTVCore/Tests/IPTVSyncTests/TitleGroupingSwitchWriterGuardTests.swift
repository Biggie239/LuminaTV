import Testing
import Foundation

/// **Wächter: Der Nutzerschalter wird nur über `TitleGroupingUserSetting.setEnabled` und `reset` geschrieben** (B-908 P7-4).
/// Nur dort zählt die Wechsel-Epoche; ein Schreiber am Setter vorbei ließe alte Stern-Aufträge weiter gelten. Wer eine
/// Ausnahme braucht, trägt sie hier bewusst ein.
@Suite struct TitleGroupingSwitchWriterGuardTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func swiftFiles(in folders: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for folder in folders {
            let base = root.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            for case let path as String in walker where path.hasSuffix(".swift") {
                result["\(folder)/\(path)"] = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            }
        }
        return result
    }

    private let setter = "TitleGroupingUserSetting.swift"
    private let guardFile = "TitleGroupingSwitchWriterGuardTests.swift"
    /// Tests, die ausdrücklich mit eigenen Defaults (Suite) schreiben und keine Epoche brauchen.
    private let suiteWriters = ["TitleGroupingReadGateTests.swift", "TitleListIdentityTests.swift"]

    /// Produktion: weder Schreibaufruf noch der Schlüsselname als Zeichenkette außerhalb des Setters; `@AppStorage` nur lesend
    /// (zwei bekannte Namen, nie mit `$`-Bindung).
    @Test func produktionSchreibtDenSchluesselNurUeberDenSetter() throws {
        let files = try swiftFiles(in: ["Packages/IPTVCore/Sources", "Apple"]).filter { !$0.key.contains("HostedTests") && !$0.key.contains("UITests") }
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        var offenders: [String] = []
        for (path, text) in files where !path.hasSuffix(setter) {
            if text.contains("\"titleGroupingEnabled\"") { offenders.append("\(path): Schlüsselname als Zeichenkette") }
            for line in text.split(separator: "\n") where line.contains("TitleGroupingUserSetting.key") {
                if line.contains(".set(") || line.contains("removeObject(") || line.contains("register(") {
                    offenders.append("\(path): \(line.trimmingCharacters(in: .whitespaces))")
                }
                if line.contains("@AppStorage"), !line.contains("observedGroupingSwitch"), !line.contains("var isOn ") {
                    offenders.append("\(path): unbekannte @AppStorage-Bindung")
                }
            }
            // Schreibende Zugriffe auf die `@AppStorage`-Variablen (Zuweisung, Umschalten); Deklarationen beginnen mit `@AppStorage`.
            for line in text.split(separator: "\n") where text.contains("@AppStorage(TitleGroupingUserSetting.key)") {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("isOn =") || code.hasPrefix("observedGroupingSwitch =") || code.contains("isOn.toggle()")
                    || code.contains("observedGroupingSwitch.toggle()") {
                    offenders.append("\(path): schreibender Zugriff \(code)")
                }
            }
            for binding in ["$observedGroupingSwitch", "$isOn"] where text.contains(binding) {
                offenders.append("\(path): Schreibbindung \(binding)")
            }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }

    /// Tests: kein `UserDefaults.standard.set` und kein `defaults.set` auf den Schlüssel, außer in den beiden Suite-Tests.
    @Test func testsSchreibenDenSchluesselNurUeberDenSetter() throws {
        let files = try swiftFiles(in: ["Packages/IPTVCore/Tests", "Apple/HostedTests"])
        #expect(files.count > 100)
        var offenders: [String] = []
        for (path, text) in files where !path.hasSuffix(guardFile) && !suiteWriters.contains(where: path.hasSuffix) {
            for line in text.split(separator: "\n") where line.contains("TitleGroupingUserSetting.key") {
                if line.contains(".set(") || line.contains("removeObject(") { offenders.append("\(path): \(line.trimmingCharacters(in: .whitespaces))") }
            }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}
