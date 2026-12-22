import Foundation
import IPTVPresence

extension LocalPresenceLink {

    /// Schritt 1 des Handschlags: das Hello der Gegenseite lesen und prüfen, dann die eigene erste `presence`
    /// senden. Das eigene Hello hat `admit` schon abgeschickt.
    func performHandshake(_ id: Int, channel: any LocalLinkChannel, reader: inout LocalFrameReader) async throws {
        let body = try await reader.next(from: channel, maximumBody: LocalLinkLimits.maxHelloLength)
        // Nicht-JSON, falsche Nonce-Länge: still schließen.
        guard let hello = LocalHello.decode(body) else { throw violation() }
        // Keine Verhandlung: Version außerhalb von [minimum, current] heißt schließen (Downgrade- und
        // Zukunftsschutz). Es folgt nichts außer dem schon gesendeten eigenen Hello.
        guard hello.version >= PresenceProtocol.minimumVersion, hello.version <= PresenceProtocol.currentVersion else {
            throw violation()
        }
        guard hello.deviceID != ownDeviceID else {
            // Reflexion: Unser eigener Browser hat unseren eigenen Dienst gefunden. Nur der Initiator kennt den
            // Dienstnamen; er merkt ihn sich für die Sitzung als „eigen“ und verbindet nie wieder.
            if let name = connections[id]?.serviceName { ownServices.insert(name) }
            throw violation()
        }
        guard connections[id] != nil else { throw violation() }
        connections[id]?.peerNonce = hello.nonce
        connections[id]?.peerDeviceID = hello.deviceID
        connections[id]?.peerVersion = hello.version
        // Ab dem Hello der Gegenseite läuft die Frist für ihren ersten versiegelten Rahmen.
        armDeadline(id, timing.firstPresenceDeadline)

        guard let key = await ports.currentKey(), connections[id] != nil else { throw violation() }
        connections[id]?.key = key
        connections[id]?.phase = .awaitingFirstPresence
        guard let payload = await ports.ownPayload(), payload.deviceID == ownDeviceID, connections[id] != nil else {
            throw violation()
        }
        try send(.presence(payload), on: id)
    }
}
