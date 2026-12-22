import Testing
import Foundation
@testable import IPTVModels

/// Die Adressregel für EPG-Senderlogos (B-904, Grenzliste Nr. 3–5): abgelehnt, nie bereinigt.
@Suite struct CleanHTTPAddressTests {
    @Test(arguments: [
        "http://logo.example/a.png",
        "https://logo.example/a.png",
        "HTTPS://logo.example/a.png",
        "Http://Logo.Example/a.png",
        "https://logo.example:8443/pfad/a.png",
        "http://192.168.0.5:8080/logos/a.png",
        "http://[2001:db8::1]/a.png",
        "http://[2001:db8::1]:8080/a.png",
        "https://logo.example"
    ])
    func cleanAddressesAreAcceptedUnchanged(_ raw: String) {
        #expect(CleanHTTPAddress.sanitized(raw) == raw)
    }

    /// Nr. 3: Schemata und Formen, die nie geladen werden dürfen.
    @Test(arguments: [
        "file:///etc/passwd",
        "file://localhost/x/logo.png",
        "data:image/png;base64,AAAA",
        "ftp://logo.example/a.png",
        "javascript:alert(1)",
        "logo.png",
        "/pfad/logo.png",
        "//logo.example/a.png",
        "",
        "   ",
        "https://",
        "http:///a.png",
        "https:logo.example/a.png"
    ])
    func foreignSchemesAndRelativeFormsAreRejected(_ raw: String) {
        #expect(CleanHTTPAddress.sanitized(raw) == nil)
    }

    /// Nr. 4: Nutzerinfo wird abgelehnt, nicht entfernt.
    @Test(arguments: [
        "https://nutzer:pass@logo.example/a.png",
        "https://nutzer@logo.example/a.png",
        "https://@logo.example/a.png",
        "https://:pass@logo.example/a.png"
    ])
    func userInfoIsRejectedNotStripped(_ raw: String) {
        #expect(CleanHTTPAddress.sanitized(raw) == nil)
    }

    /// Nr. 5: Query und Fragment (auch leere) — Default-Deny, Nutzerentscheid 2026-11-24.
    @Test(arguments: [
        "https://logo.example/a.png?w=200",
        "https://logo.example/a.png?token=geheim",
        "https://logo.example/a.png?",
        "https://logo.example/a.png#frag",
        "https://logo.example/a.png#",
        "https://logo.example/a.png?w=1#frag"
    ])
    func queryAndFragmentAreRejected(_ raw: String) {
        #expect(CleanHTTPAddress.sanitized(raw) == nil)
    }

    @Test func theLengthLimitIsInclusive() {
        let prefix = "https://logo.example/"
        let genau = prefix + String(repeating: "a", count: CleanHTTPAddress.maxUTF8Bytes - prefix.utf8.count)
        #expect(genau.utf8.count == CleanHTTPAddress.maxUTF8Bytes)
        #expect(CleanHTTPAddress.sanitized(genau) == genau)
        #expect(CleanHTTPAddress.sanitized(genau + "a") == nil)
    }

    /// Die Grenze gilt für UTF-8-Bytes, nicht für `String.count`: Ein sichtbares
    /// Zeichen kann mehrere Bytes belegen. Je Baustein genau an der Grenze: ein Byte darunter und
    /// genau darauf wird angenommen, ein Byte darüber abgelehnt.
    @Test(arguments: ByteBoundaryFixtures.units)
    func theByteLimitHoldsForMultiByteCharacters(_ unit: ByteBoundaryFixtures.Unit) {
        let prefix = "https://logo.example/"
        let free = CleanHTTPAddress.maxUTF8Bytes - prefix.utf8.count
        let units = free / unit.bytes
        let filler = String(repeating: "a", count: free - units * unit.bytes)
        let exact = prefix + String(repeating: unit.text, count: units) + filler
        #expect(exact.utf8.count == CleanHTTPAddress.maxUTF8Bytes)
        #expect(CleanHTTPAddress.sanitized(exact) == exact)

        // Ein Byte mehr: darüber.
        #expect(CleanHTTPAddress.sanitized(exact + "a") == nil)
        // Der Kern des Befunds: ein weiterer Baustein — nach `count` unter 512, nach Bytes darüber.
        let overByBytes = prefix + String(repeating: unit.text, count: units + 1) + filler
        #expect(overByBytes.utf8.count > CleanHTTPAddress.maxUTF8Bytes)
        #expect(CleanHTTPAddress.sanitized(overByBytes) == nil)
        if unit.bytes > 1 { #expect(overByBytes.count < CleanHTTPAddress.maxUTF8Bytes) }
    }
}
