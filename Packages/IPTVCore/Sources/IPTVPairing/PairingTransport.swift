import Foundation

/// Nachrichten-orientierter Kanal (W1): ein `send`/`receive` transportiert genau eine
/// `PairingMessage.encoded()`-Nutzlast. Die Byte-Framing-Details eines konkreten Transports
/// (z. B. TCP über `LengthPrefixFraming`, Task 6) bleiben hinter diesem Protokoll verborgen.
public protocol PairingChannel: Sendable {
    func send(_ data: Data) async throws
    /// B-953: reicht `data` **synchron** ein und liefert den Abschluss (Vorgabe in `PairingHandoff.swift`).
    func submit(_ data: Data) throws -> PairingSendCompletion
    func receive() async throws -> Data
    /// W4: baut den Kanal explizit ab. Aufrufer (`ReceiverCoordinator.negotiate`,
    /// `SenderCoordinator.run`) rufen dies in einem `defer`, damit die zugrunde liegende
    /// `NWConnection` nicht erst auf einen nicht-deterministischen `deinit`-Zeitpunkt warten muss —
    /// weder auf dem Erfolgs- noch auf dem Fehlerpfad.
    func close()
}

/// iPhone-Rolle: baut eine Verbindung zu der auf der Apple TV per QR beworbenen Sitzung auf.
public protocol PairingTransport: Sendable {
    func connect(to info: QRHandshakeInfo) async throws -> any PairingChannel
}

/// TV-Rolle (K3-Fix): liefert einen STROM eingehender Verbindungen, NICHT nur die erste — eine
/// einzelne fehlerhafte/böswillige Verbindung darf die Sitzung nicht beenden (s. `ReceiverCoordinator`).
public protocol PairingAdvertiser: Sendable {
    func advertise(serviceName: String) async throws -> AsyncThrowingStream<any PairingChannel, Error>
}

public enum PairingTransportError: Error, Equatable {
    case notFound
    case timedOut
    /// W6: iOS meldet eine verweigerte Local-Network-Berechtigung NICHT als eigenen Fehlerfall,
    /// sondern als `.waiting` mit `kDNSServiceErr_PolicyDenied` — ohne diese Auswertung (Task 6)
    /// sucht der Browser still und endlos weiter.
    case localNetworkDenied
}
