import Foundation
import Testing
@testable import IPTVKeyVending

/// Fehlerkörper vor dem Dienst (B-911). Nutzt `StubbedNetwork` aus `HTTPKeyVendorTransportTests.swift`.
@Suite struct KeyVendorRefusalTests {
    private func transport(_ network: StubbedNetwork) -> HTTPKeyVendorTransport {
        HTTPKeyVendorTransport(baseURL: network.baseURL, session: network.makeSession())
    }

    /// B-911: Vor der eigenen Domain antwortet auch die Firewall von Cloudflare mit 401 oder 403, aber ohne das Urteil
    /// des Dienstes. Das ist ein vorübergehender Fehler, keine Sperre des Geräts.
    @Test(arguments: [
        (401, "<html><title>Attention Required! | Cloudflare</title></html>"),
        (403, "<html><title>Attention Required! | Cloudflare</title></html>"),
        (403, ""),
        (403, #"{"error":"untrusted"}"#),
        (401, #"{"error":"blocked"}"#),
        (403, #"{"message":"blocked"}"#),
    ])
    func refusalsWithoutTheServiceVerdictAreTemporary(status: Int, body: String) async throws {
        try await withStubbedNetwork(.response(status: status, body: body)) { network in
            await #expect(throws: KeyVendingError.unavailable) {
                _ = try await transport(network).requestKey(keyID: "k", challenge: "c", assertion: Data())
            }
            await #expect(throws: KeyVendingError.unavailable) {
                _ = try await transport(network).challenge()
            }
        }
    }
}
