import Foundation

/// Verschlüsselte Nutzlast der Kopplung: pro `sourceID` das rohe Secret (M3U-URL als UTF-8 bzw.
/// JSON-`XtreamCredentialPayload`) — exakt die `Data`, die B-517 unter `credentialRef` ablegt.
public struct PairingPayload: Codable, Sendable, Equatable {
    public var secretsBySourceID: [UUID: Data]
    public init(secretsBySourceID: [UUID: Data]) { self.secretsBySourceID = secretsBySourceID }
    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public static func decoded(from data: Data) throws -> PairingPayload {
        try JSONDecoder().decode(PairingPayload.self, from: data)
    }
}
