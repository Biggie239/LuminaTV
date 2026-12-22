import Foundation
import IPTVModels
import IPTVSync

/// Geschlossene, sanierte Fehler (ADR-0002-Muster wie `SeriesLoadError`) — KEIN Logger in
/// diesem Modul, keine Panel-URLs/Zugangsdaten in Fehlern.
public enum MetadataError: Error, Sendable, Equatable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// Payload/Quelle unbrauchbar (kaputtes Xtream-Secret, nicht-numerische streamID, Quelle
    /// unterstützt keine Metadaten).
    case invalidSource
    /// Transport-/Netzwerkfehler. Nur der sanitierte Code.
    case network(URLError.Code?)
    /// Panel antwortet mit `auth != 1` oder unlesbarem JSON.
    case badResponse

    /// Nur fehlendes Internet rechtfertigt den gezielten Offline-Rahmen der Filmseite.
    /// Timeouts, unerreichbare Wirte und Providerfehler behalten ihre allgemeine Fehlerführung —
    /// welche Codes „kein Weg ins Netz" bedeuten, entscheidet allein
    /// `NoConnectionClassification` (Begründung der Menge dort).
    public var needsOfflineMetadataGuidance: Bool {
        guard case let .network(code) = self else { return false }
        return NoConnectionClassification.indicatesNoConnection(code)
    }
}

/// Lädt quellen-neutrale Metadaten für einen einzelnen Stream on-demand (kein Persistenz-Cache,
/// siehe Design-Doc B-109). Die spätere TMDB-Anreicherung dockt an diesem Protokoll an, ohne
/// dass Aufrufer (UI) angepasst werden müssen.
public protocol MetadataProvider: Sendable {
    func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata
}
