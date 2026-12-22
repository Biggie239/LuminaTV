#if DEBUG
import Testing
import Foundation
@testable import IPTVModels

/// B-908 P5c (Plan §29.15 A1, Nutzerentscheid E1): Entscheidung und strenger Parser des Umgebungsnachweises.
/// Wie der Nachweis selbst nur in Debug-Builds übersetzt.
@Suite struct CloudKitSigningEvidenceTests {
    typealias Evidence = CloudKitSigningEvidence

    // MARK: Entscheidung

    private func facts(
        environment: Evidence.Entry<String> = .value("Development"), signed: Evidence.Entry<Bool> = .value(true),
        profile: Evidence.Entry<Bool> = .value(true)
    ) -> Evidence.Facts {
        .init(environment: environment, signedGetTaskAllow: signed, profileGetTaskAllow: profile)
    }

    @Test func nurAusdruecklichesDevelopmentMitErlaubtemGetTaskAllowOeffnet() {
        #expect(Evidence.isDevelopment(facts()))
    }

    @Test func jederFehlendeFalscheOderFremdeBelegHaeltDasTorZu() {
        #expect(!Evidence.isDevelopment(facts(environment: .absent)), "fehlende Umgebung")
        #expect(!Evidence.isDevelopment(facts(environment: .wrongType)), "falscher Typ")
        #expect(!Evidence.isDevelopment(facts(environment: .unreadable)), "Signatur unlesbar (auch Simulator, Fat)")
        #expect(!Evidence.isDevelopment(facts(environment: .value("Production"))), "Archiv, TestFlight, App Store")
        #expect(!Evidence.isDevelopment(facts(environment: .value("development"))), "nur genau Development")
        #expect(!Evidence.isDevelopment(facts(signed: .absent)))
        #expect(!Evidence.isDevelopment(facts(signed: .value(false))))
        #expect(!Evidence.isDevelopment(facts(signed: .wrongType)))
        #expect(!Evidence.isDevelopment(facts(profile: .unreadable)), "kein Profil")
        #expect(!Evidence.isDevelopment(facts(profile: .value(false))), "ungeeignetes Profil (Ad-hoc, Store)")
        #expect(!Evidence.isDevelopment(facts(profile: .absent)))
    }

    @Test func eintraegeUnterscheidenTypUndFehlen() {
        let plist: [String: Any] = ["s": "Development", "b": true, "zahl": 1, "text": "ja"]
        #expect(Evidence.stringEntry(plist, "s") == .value("Development"))
        #expect(Evidence.stringEntry(plist, "b") == .wrongType)
        #expect(Evidence.stringEntry(plist, "fehlt") == .absent)
        #expect(Evidence.stringEntry(nil, "s") == .unreadable)
        #expect(Evidence.boolEntry(plist, "b") == .value(true))
        #expect(Evidence.boolEntry(plist, "zahl") == .wrongType, "die Zahl 1 ist kein Boolean")
        #expect(Evidence.boolEntry(plist, "text") == .wrongType)
        #expect(Evidence.boolEntry(nil, "b") == .unreadable)
    }

    // MARK: Parser

    private func be(_ value: Int) -> Data { Data((0..<4).reversed().map { UInt8((value >> (8 * $0)) & 0xFF) }) }
    private func le(_ value: Int) -> Data { Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) }) }

    private struct Layout {
        var magic = 0xFEED_FACF
        var commandSize = 16
        /// Zusätzliche Bytes in `sizeofcmds` über die Länge des Befehls hinaus (negativ: zu klein).
        var sizeofcmdsDelta = 0
        var superMagic = 0xFADE_0CC0
        var superSizeDelta = 0
        var slotCount = 1
        var slotType = 5
        var blobMagic = 0xFADE_7171
        var blobSizeDelta = 0
        var secondSlot = false
        /// Überschreibt `ncmds` (Vorgabe: Zahl der gebauten Befehle).
        var commandCount: Int?
        var secondSignature = false
        /// Die Signatur-Daten liegen innerhalb des Befehlsbereichs (in der Nutzlast eines Folgebefehls).
        var signatureInsideCommands = false
    }

    /// Dünne Mach-O-Datei mit einem Signatur-Befehl und einem Superblob; jede Abweichung des `Layout` bricht eine Grenze.
    private func machO(_ entitlements: [String: Any], _ layout: Layout = Layout()) throws -> Data {
        let xml = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let blob = be(layout.blobMagic) + be(xml.count + 8 + layout.blobSizeDelta) + xml
        let slots = layout.secondSlot ? 2 : 1
        let tableEnd = 12 + slots * 8
        var superBlob = be(layout.superMagic) + be(tableEnd + blob.count + layout.superSizeDelta) + be(layout.secondSlot ? 2 : layout.slotCount)
        superBlob += be(layout.slotType) + be(tableEnd)
        if layout.secondSlot { superBlob += be(5) + be(tableEnd) }
        superBlob += blob
        func signature(at offset: Int) -> Data { le(0x1D) + le(layout.commandSize) + le(offset) + le(superBlob.count) }
        var commands: Data
        var built = 1
        if layout.signatureInsideCommands {
            commands = signature(at: 32 + 16 + 8) + le(2) + le(8 + superBlob.count) + superBlob
            superBlob = Data()
            built = 2
        } else if layout.secondSignature {
            commands = signature(at: 32 + 32) + signature(at: 32 + 32)
            built = 2
        } else {
            commands = signature(at: 48)
        }
        let header = le(layout.magic) + le(0) + le(0) + le(0) + le(layout.commandCount ?? built)
            + le(max(commands.count + layout.sizeofcmdsDelta, 0)) + le(0) + le(0)
        return header + commands + superBlob
    }

    private let sample: [String: Any] = ["get-task-allow": true, "com.apple.developer.icloud-container-environment": "Development"]

    @Test func derParserLiestDieSignierteUmgebungUndDenSchalter() throws {
        let plist = try #require(Evidence.signedEntitlements(fromExecutable: try machO(sample)))
        #expect(plist["get-task-allow"] as? Bool == true)
        #expect(plist["com.apple.developer.icloud-container-environment"] as? String == "Development")
    }

    @Test func derParserGibtBeiJederBeschaedigtenGrenzeNilZurueck() throws {
        func parsed(_ change: (inout Layout) -> Void) throws -> [String: Any]? {
            var layout = Layout()
            change(&layout)
            return Evidence.signedEntitlements(fromExecutable: try machO(sample, layout))
        }
        #expect(try parsed { _ in } != nil, "Kontrolle: das unveränderte Layout liest")
        #expect(try parsed { $0.magic = 0xBEBA_FECA } == nil, "Fat oder fremd")
        #expect(try parsed { $0.sizeofcmdsDelta = -4 } == nil, "Befehl ragt über sizeofcmds hinaus")
        #expect(try parsed { $0.sizeofcmdsDelta = 4000 } == nil, "sizeofcmds größer als die Datei")
        #expect(try parsed { $0.sizeofcmdsDelta = 4 } == nil, "Restbytes: sizeofcmds größer als die Summe der Befehle")
        #expect(try parsed { $0.commandCount = 2 } == nil, "ncmds größer als vorhanden (Folgebefehl fehlt)")
        #expect(try parsed { $0.secondSignature = true } == nil, "zwei Signaturbefehle")
        #expect(try parsed { $0.signatureInsideCommands = true } == nil, "Signatur ragt in den Befehlsbereich")
        #expect(try parsed { $0.commandSize = 12 } == nil, "Signaturbefehl kleiner als 16 Byte")
        #expect(try parsed { $0.superMagic = 0xFADE_0CC1 } == nil, "falsche Superblob-Kennung")
        #expect(try parsed { $0.superSizeDelta = 64 } == nil, "Superblob größer als die Signatur")
        #expect(try parsed { $0.slotCount = 40 } == nil, "Slot-Tabelle ragt aus dem Blob")
        #expect(try parsed { $0.slotType = 7 } == nil, "kein Slot vom Typ Entitlements")
        #expect(try parsed { $0.blobMagic = 0xFADE_7172 } == nil, "DER statt XML")
        #expect(try parsed { $0.blobSizeDelta = 400 } == nil, "Entitlements-Blob über den Superblob hinaus")
        #expect(try parsed { $0.secondSlot = true } == nil, "zwei Entitlements-Slots sind mehrdeutig")
        #expect(Evidence.signedEntitlements(fromExecutable: Data()) == nil)
        let full = try machO(sample)
        #expect(Evidence.signedEntitlements(fromExecutable: full.prefix(full.count - 6)) == nil, "abgeschnitten")
    }

    private func profile(_ entitlements: [String: Any]) throws -> Data {
        let xml = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "T", "Entitlements": entitlements], format: .xml, options: 0)
        return Data([0x30, 0x82, 0x01]) + xml + Data([0x00, 0x05])
    }

    @Test func dasProfilLiefertSeineEntitlementsNurAusEinemVollstaendigenXml() throws {
        let plist = try #require(Evidence.profileEntitlements(fromProfile: try profile(["get-task-allow": false])))
        #expect(plist["get-task-allow"] as? Bool == false)
        let one = try profile(["get-task-allow": true])
        let doubled = one + one
        #expect(Evidence.profileEntitlements(fromProfile: doubled) == nil, "zweites XML ist mehrdeutig")
        #expect(Evidence.profileEntitlements(fromProfile: Data([1, 2, 3])) == nil)
        let cut = try profile(["get-task-allow": true]).dropLast(12)
        #expect(Evidence.profileEntitlements(fromProfile: Data(cut)) == nil, "ohne Ende")
        let noEntitlements = try PropertyListSerialization.data(fromPropertyList: ["Name": "T"], format: .xml, options: 0)
        #expect(Evidence.profileEntitlements(fromProfile: noEntitlements) == nil)
    }
}
#endif
