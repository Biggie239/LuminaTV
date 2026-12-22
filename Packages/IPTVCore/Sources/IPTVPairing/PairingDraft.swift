import Foundation

/// Art des per Draft-Sitzung übertragenen Inhalts (B-525 Task 6, additiv zu B-520/v1). Bestimmt,
/// wie die Empfangsseite `PairingDraftPayload.secret` interpretiert:
/// - `.m3u`: die Playlist-URL selbst (UTF-8), identisch zu `SourceFormLogic.encodeSecret(kind:
///   .m3uURL, ...)`.
/// - `.xtream`: JSON-kodierter `XtreamCredentialPayload` (IPTVSync) — `IPTVPairing` darf `IPTVSync`
///   nicht importieren (Modul-Grenze), das Secret bleibt hier bewusst ein opaker `Data`-Blob.
/// - `.mdblistKey`: der persönliche MDBList-Schlüssel des Nutzers (UTF-8, B-909 PR 4). Gehört
///   ausschließlich zu Sitzungen der Fassung `PairingProtocol.keyVersion`. Der Empfänger prüft ihn an
///   der Vertrauensgrenze (`MDBListKeyConfiguration.receivedKey(from:)`) und speichert ihn erst nach
///   erfolgreichem Kontoabruf.
/// - `.tmdbKey`: der TMDB-API-Key selbst (UTF-8). **Seit B-822 (PR 5b) wird er weder gesendet noch
///   angenommen** — es gibt keinen eigenen TMDB-Schlüssel mehr. Der Fall bleibt nur, damit die
///   Anfrage eines Geräts mit Version 1.1 (`.needDraft(kinds: [.tmdbKey])`) dekodierbar bleibt und
///   sauber abgelehnt werden kann, statt als unlesbare Nachricht zu scheitern. Siehe `supported`.
public enum PairingDraftKind: String, Codable, Sendable, Hashable {
    case m3u
    case xtream
    case tmdbKey
    case mdblistKey

    /// Die Arten, die diese Version überträgt und annimmt. `.tmdbKey` fehlt bewusst.
    public static let supported: Set<PairingDraftKind> = [.m3u, .xtream, .mdblistKey]

    /// Die Arten, die eine Sitzung **dieser QR-Fassung** tragen darf: Quellen-Sitzungen (Fassung 2) nur
    /// Quellen, die Schlüssel-Sitzung (Fassung 3) nur den MDBList-Schlüssel. Beide Seiten schneiden damit
    /// jede Anfrage und jede Nutzlast auf ihre Fassung zu — eine Art, die nicht zur Fassung gehört, wird
    /// wie eine nicht unterstützte behandelt.
    public static func supported(forVersion version: UInt8) -> Set<PairingDraftKind> {
        switch version {
        case PairingProtocol.draftVersion: [.m3u, .xtream]
        case PairingProtocol.keyVersion: [.mdblistKey]
        default: []
        }
    }
}

/// Verschlüsselte Nutzlast einer Draft-Sitzung (v2) — Gegenstück zu `PairingPayload` (B-520), aber
/// GENAU EIN Inhalt statt eines `sourceID`-Dictionaries: eine Draft-Sitzung überträgt eine NEUE
/// Quelle (seit B-822 kein TMDB-Key mehr), keine Zuordnung zu einer bereits existierenden `sourceID`.
///
/// `secret` liegt in EXAKT demselben Format wie die klassische Kopplung (s. `PairingDraftKind`-Doku
/// oben) — dieselben Bytes, die `AddSourceService.addSource` ohnehin
/// erwarten.
public struct PairingDraftPayload: Codable, Sendable, Equatable {
    public var kind: PairingDraftKind
    public var displayName: String
    public var secret: Data

    public init(kind: PairingDraftKind, displayName: String, secret: Data) {
        self.kind = kind
        self.displayName = displayName
        self.secret = secret
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public static func decoded(from data: Data) throws -> PairingDraftPayload {
        try JSONDecoder().decode(PairingDraftPayload.self, from: data)
    }
}
