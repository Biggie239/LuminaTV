import Foundation

/// Reine Draht-Format-Helfer (W1) — 4-Byte-Big-Endian-Länge + Body für EINE Nachricht. Wird
/// ausschließlich von `NetworkPairingTransport`s `NWConnectionPairingChannel` benutzt, deren
/// Exact-Read-Loop (`receiveExactly`) erst die 4 Header-Bytes, dann exakt `length` Body-Bytes direkt
/// von der `NWConnection` liest — die In-Memory-Fakes (Task 5) liefern bereits nachrichtenweise und
/// brauchen dieses Framing nicht.
///
/// **M2-Entscheidung:** eine frühere `unframe(buffer:)`-Funktion (schneidet Nachrichten aus einem
/// akkumulierten Byte-Puffer) wurde ENTFERNT statt behalten — sie hatte in der Produktion nie einen
/// Aufrufer (der reale Transport liest bewusst exakt-Byte-für-Byte statt puffernd/demultiplexend,
/// s. `NWConnectionPairingChannel.receiveExactly`) und ihr Doc-Kommentar behauptete fälschlich das
/// Gegenteil. Sollte ein künftiger Transport echtes Puffer-Demultiplexing brauchen (z. B. mehrere
/// Nachrichten pro TCP-Chunk ohne Zwischen-`receive()`-Aufrufe), gehört diese Funktion samt eigener,
/// auf DIESEN Bedarf zugeschnittener Tests dann gezielt neu dazu — nicht spekulativ vorab.
public enum LengthPrefixFraming {
    /// Cap gegen Memory-DoS (K4/W1) — eine Pairing-Nachricht ist winzig (URLs/JSON-Zugangsdaten,
    /// keine Medien); 1 MiB ist großzügig bemessen.
    public static let maxFrameLength = 1 * 1024 * 1024

    public enum FramingError: Error, Equatable {
        case frameTooLarge
        /// K4: eine deklarierte Länge von `0` — vier Null-Bytes von IRGENDEINEM LAN-Gerät genügen,
        /// da die Kopplung vor der Verschlüsselung unauthentifiziert ist. Kein gültiger
        /// Pairing-Nachrichtenkörper ist je 0 Bytes groß (das kleinste JSON-Objekt ist `{}`, > 0
        /// Bytes) — `length == 0` ist also IMMER ein ungültiger Rahmen, nie ein legitimer Leerfall.
        case invalidFrame
    }

    /// Baut EINE Nachricht auf Draht-Format (4-Byte-Längenpräfix + Body). Wirft statt still eine
    /// ungültige (weil in `UInt32` überlaufende oder den Cap sprengende) Länge zu erzeugen — hier
    /// laufen reale Payloads durch den Pfad, kein reiner Test-Aufruf mehr.
    ///
    /// #8-Fix: `frame(_:)` erzeugte für leere `data` bisher klaglos einen
    /// 0-Byte-Frame — die Gegenseite hätte ihn über `validate(length:)` sofort verworfen (kein
    /// gültiger Pairing-Nachrichtenkörper ist je 0 Bytes groß, s. dort). In der Produktion ruft nur
    /// `NWConnectionPairingChannel.send` diese Funktion auf, IMMER mit einer echten
    /// `PairingMessage.encoded()`-Nutzlast (nie leer) — dieser Guard macht die Asymmetrie trotzdem
    /// explizit statt sie nur beim Empfänger stillschweigend vorauszusetzen.
    public static func frame(_ data: Data) throws -> Data {
        guard !data.isEmpty else { throw FramingError.invalidFrame }
        guard data.count <= maxFrameLength else { throw FramingError.frameTooLarge }
        var length = UInt32(data.count).bigEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(data)
        return framed
    }

    /// Dekodiert einen 4-Byte-Big-Endian-Längenheader.
    public static func decodeLength(_ header: Data) -> UInt32 {
        header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// Prüft eine dekodierte Länge GEGEN BEIDE Grenzen, BEVOR der Aufrufer versucht, so viele
    /// Body-Bytes zu lesen (K4). Die reine Obergrenzen-Prüfung allein reichte nicht: `length == 0`
    /// lief bisher unvalidiert durch bis zu
    /// `connection.receive(minimumIncompleteLength: 0, maximumLength: 0)` — ein von jedem
    /// LAN-Gerät fernauslösbarer, undefinierter Aufruf.
    public static func validate(length: UInt32) throws {
        guard length > 0 else { throw FramingError.invalidFrame }
        guard length <= maxFrameLength else { throw FramingError.frameTooLarge }
    }
}
