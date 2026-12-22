import Foundation

/// Ein offener Kanal zu einem anderen Gerät im lokalen Netz (B-860 PR 3b). Der Kanal liefert Bytes in
/// beliebig geschnittenen Blöcken; das Rahmen-Format (`PresenceFraming`) setzt der Link darauf auf.
///
/// Der Port enthält bewusst kein Netzwerk-Framework: Der Handschlag-Automat ist so ohne Netz testbar
/// (In-Memory-Fake mit gekreuzten Paaren), der echte Transport (`NWListener`/`NWBrowser`) folgt getrennt.
public protocol LocalLinkChannel: Sendable {
    /// Schickt Bytes. Wirft, wenn der Kanal zu ist.
    func send(_ data: Data) async throws
    /// Der nächste ankommende Block. Wirft, sobald der Kanal endet (geschlossen oder Fehler); ein
    /// abgebrochener Aufruf kehrt ebenfalls mit einem Fehler zurück.
    func receive() async throws -> Data
    /// Schließt den Kanal. Idempotent; weckt ein wartendes `receive()` mit einem Fehler.
    func close()
}

/// Ergebnis der Dienstsuche.
public enum LocalLinkDiscovery: Sendable, Equatable {
    /// Ein Dienst ist aufgetaucht (der eigene eingeschlossen: Bonjour meldet ihn auch dem eigenen Browser).
    case found(serviceName: String)
    case lost(serviceName: String)
    /// Das System hat „Lokales Netzwerk“ verweigert. Nur der Browser ist betroffen.
    case permissionDenied
}

/// Der Netz-Port des Links.
public protocol LocalLinkTransport: Sendable {
    /// Veröffentlicht den Dienst und liefert jede ankommende Verbindung. Der Strom endet mit dem Abbruch
    /// des Verbrauchers; er puffert höchstens die ältesten 8 wartenden Verbindungen (`.bufferingOldest(8)`).
    func advertise(serviceName: String) -> AsyncStream<any LocalLinkChannel>
    /// Sucht fremde Dienste desselben Typs.
    func browse() -> AsyncStream<LocalLinkDiscovery>
    /// Verbindet zu einem entdeckten Dienst.
    func connect(to serviceName: String) async throws -> any LocalLinkChannel
}
