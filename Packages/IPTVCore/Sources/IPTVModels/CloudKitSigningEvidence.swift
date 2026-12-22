#if DEBUG
import Foundation

/// **Umgebungsnachweis des Debug-Schreib-Öffners** (B-908 P5c, Plan §29.15 A1, Nutzerentscheid E1): `DEBUG` ist keine
/// Grenze der CloudKit-Umgebung, zur Laufzeit gilt das **signierte Entitlement**. Der Öffner wirkt nur, wenn die Signatur
/// der eigenen Programmdatei `com.apple.developer.icloud-container-environment` **ausdrücklich** als Text `Development`
/// nennt und `get-task-allow = true` trägt, und das eingebettete Profil `get-task-allow = true` erlaubt. Fehlend,
/// falsch typisiert, unlesbar, `Production` oder fremd heißt: zu. Auch der Simulator ist zu (kein Sonderfall).
///
/// Die Debug-Konfiguration trägt den Wert über eigene Entitlements-Dateien (`Apple/<Plattform>/…-Debug.entitlements`,
/// `project.yml`); Release und Archive nennen ihn nicht. Das Entwicklungsprofil allein trägt den Nachweis nicht: Es erlaubt
/// `Production` und `Development`. Die ganze Datei gibt es nur in Debug-Builds.
enum CloudKitSigningEvidence {
    /// Ein gelesener Eintrag: unlesbare Quelle, fehlender Schlüssel, falscher Typ oder der Wert.
    enum Entry<Value: Equatable & Sendable>: Equatable, Sendable {
        case unreadable, absent, wrongType, value(Value)
    }

    struct Facts: Equatable, Sendable {
        var environment: Entry<String>
        var signedGetTaskAllow: Entry<Bool>
        var profileGetTaskAllow: Entry<Bool>
    }

    static let environmentKey = "com.apple.developer.icloud-container-environment"
    static let getTaskAllowKey = "get-task-allow"

    /// **Die Entscheidung** (rein): nur ausdrückliches `Development`, signiertes und im Profil erlaubtes `get-task-allow`.
    static func isDevelopment(_ facts: Facts) -> Bool {
        facts.environment == .value("Development") && facts.signedGetTaskAllow == .value(true)
            && facts.profileGetTaskAllow == .value(true)
    }

    // MARK: Lesen der echten App

    /// Der Nachweis des laufenden Prozesses, einmal je Prozess gelesen.
    static let currentIsDevelopment: Bool = isDevelopment(currentFacts())

    static func currentFacts(bundle: Bundle = .main) -> Facts {
        var signed: [String: Any]?
        if let url = bundle.executableURL, let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            signed = signedEntitlements(fromExecutable: data)
        }
        var profile: [String: Any]?
        if let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url) {
            profile = profileEntitlements(fromProfile: data)
        }
        return Facts(
            environment: stringEntry(signed, environmentKey), signedGetTaskAllow: boolEntry(signed, getTaskAllowKey),
            profileGetTaskAllow: boolEntry(profile, getTaskAllowKey))
    }

    static func stringEntry(_ dictionary: [String: Any]?, _ key: String) -> Entry<String> {
        guard let dictionary else { return .unreadable }
        guard let raw = dictionary[key] else { return .absent }
        return (raw as? String).map(Entry.value) ?? .wrongType
    }

    static func boolEntry(_ dictionary: [String: Any]?, _ key: String) -> Entry<Bool> {
        guard let dictionary else { return .unreadable }
        guard let raw = dictionary[key] else { return .absent }
        // Ein echter Boolean, keine Zahl 0/1.
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .wrongType }
        return .value(number.boolValue)
    }

    // MARK: Parser (rein, streng: jede Unstimmigkeit ist `nil`)

    private static let machMagic = 0xFEED_FACF
    private static let codeSignatureCommand = 0x1D
    private static let superBlobMagic = 0xFADE_0CC0
    private static let entitlementsBlobMagic = 0xFADE_7171
    private static let entitlementsSlotType = 5

    /// Entitlements aus der Code-Signatur einer **dünnen** 64-Bit-Mach-O-Datei (kleine Endianz). Zuerst wird der **ganze**
    /// Befehlsbereich geprüft: alle `ncmds` Befehle liegen vollständig in `sizeofcmds`, ihre Größen ergeben genau
    /// `sizeofcmds`, es gibt genau einen Signaturbefehl, und dessen Daten beginnen hinter dem Befehlsbereich. Fat-Dateien,
    /// fehlende Signatur und jede Unstimmigkeit liefern `nil`.
    static func signedEntitlements(fromExecutable data: Data) -> [String: Any]? {
        guard readLE(data, 0) == machMagic, let count = readLE(data, 16), let total = readLE(data, 20),
              count <= 512, total >= 0, 32 + total <= data.count else { return nil }
        let end = 32 + total
        var offset = 32
        var signature: (start: Int, length: Int)?
        for _ in 0..<count {
            guard offset + 8 <= end, let cmd = readLE(data, offset), let size = readLE(data, offset + 4),
                  size >= 8, offset + size <= end else { return nil }
            if cmd == codeSignatureCommand {
                guard signature == nil, size >= 16, let start = readLE(data, offset + 8),
                      let length = readLE(data, offset + 12) else { return nil }
                signature = (start, length)
            }
            offset += size
        }
        guard offset == end, let signature, signature.start >= end else { return nil }
        return entitlements(inSuperBlob: data, start: signature.start, length: signature.length)
    }

    /// Superblob der Signatur (große Endianz): eigene Länge, Slot-Tabelle innerhalb des Blobs, genau ein Slot vom Typ 5
    /// mit dem XML-Entitlements-Blob.
    private static func entitlements(inSuperBlob data: Data, start: Int, length: Int) -> [String: Any]? {
        guard length >= 12, start >= 0, start + length <= data.count, readBE(data, start) == superBlobMagic,
              let size = readBE(data, start + 4), size >= 12, size <= length,
              let slots = readBE(data, start + 8), slots <= 64, 12 + slots * 8 <= size else { return nil }
        var found: [String: Any]?
        for slot in 0..<slots {
            guard let type = readBE(data, start + 12 + slot * 8), let offset = readBE(data, start + 16 + slot * 8) else { return nil }
            guard type == entitlementsSlotType else { continue }
            guard found == nil, offset >= 12 + slots * 8, offset + 8 <= size,
                  readBE(data, start + offset) == entitlementsBlobMagic,
                  let blobSize = readBE(data, start + offset + 4), blobSize > 8, offset + blobSize <= size,
                  let plist = propertyList(data.subdata(in: (start + offset + 8)..<(start + offset + blobSize)))
            else { return nil }
            found = plist
        }
        return found
    }

    /// Entitlements-Wörterbuch eines `embedded.mobileprovision` (CMS mit Klartext-Plist). Das XML muss vollständig und
    /// **genau einmal** vorkommen (`<?xml` … `<plist` … `</plist>`).
    static func profileEntitlements(fromProfile data: Data) -> [String: Any]? {
        let marks = ["<?xml", "<plist", "</plist>"].map { Data($0.utf8) }
        let ranges = marks.map { mark in ranges(of: mark, in: data) }
        guard ranges.allSatisfy({ $0.count == 1 }), let from = ranges[0].first, let open = ranges[1].first,
              let to = ranges[2].first, from.lowerBound < open.lowerBound, open.lowerBound < to.lowerBound,
              let plist = propertyList(data.subdata(in: from.lowerBound..<to.upperBound)) else { return nil }
        return plist["Entitlements"] as? [String: Any]
    }

    private static func ranges(of mark: Data, in data: Data) -> [Range<Data.Index>] {
        var result: [Range<Data.Index>] = []
        var from = data.startIndex
        while from < data.endIndex, let found = data.range(of: mark, in: from..<data.endIndex) {
            result.append(found)
            from = found.upperBound
        }
        return result
    }

    private static func propertyList(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func readLE(_ data: Data, _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (0..<4).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) }
    }

    private static func readBE(_ data: Data, _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (0..<4).reduce(0) { ($0 << 8) | Int(data[data.startIndex + offset + $1]) }
    }
}
#endif
