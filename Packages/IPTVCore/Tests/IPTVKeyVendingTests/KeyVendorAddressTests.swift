import Foundation
import Testing
@testable import IPTVKeyVending

/// Die Adresse des Schlüssel-Dienstes steht im Code und in beiden `Info.plist` (B-911). Läuft sie auseinander,
/// fiele die erzwungene Verschlüsselung für diesen Host still weg: Die App erlaubt sonst auch HTTP, weil viele
/// Quellen der Nutzer nichts anderes anbieten.
@Suite struct KeyVendorAddressTests {
    @Test(arguments: ["iOS", "tvOS"])
    func theServiceHostEnforcesHTTPSInTheInfoPlist(platform: String) throws {
        let url = try #require(HTTPKeyVendorTransport.productionURL)
        #expect(url.scheme == "https")
        let host = try #require(url.host())

        // `<Wurzel>/Packages/IPTVCore/Tests/IPTVKeyVendingTests/<Datei>.swift`
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Apple/\(platform)/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let transport = try #require(plist["NSAppTransportSecurity"] as? [String: Any])
        let domains = try #require(transport["NSExceptionDomains"] as? [String: [String: Any]])

        let exception = try #require(domains[host], "Der Dienst fehlt in den Ausnahmen von \(platform).")
        #expect(exception["NSExceptionAllowsInsecureHTTPLoads"] as? Bool == false)
    }
}
