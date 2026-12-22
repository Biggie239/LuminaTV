import Foundation
import IPTVModels
import IPTVProviders

/// Geschlossenes Ergebnis des Serien-Detail-Abrufs — bewusst KEIN roher `Error`/URL-Payload
/// (ADR 0002, Muster aus `ResolveError`/`ConnectionTestOutcome`): weder die Panel-URL noch die
/// enthaltenen Zugangsdaten dürfen nach außen dringen.
public enum SeriesLoadError: Error, Sendable, Equatable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// Payload/Quelle unbrauchbar (kaputtes Xtream-Secret, nicht-numerische seriesID, Quelle
    /// nicht `.xtream` — M3U/Stalker kennen keine Serien).
    case invalidSource
    /// Transport-/Netzwerkfehler beim Laden von `get_series_info`. Nur der sanitierte Code.
    case network(URLError.Code?)
    /// Panel antwortet mit `auth != 1` oder unlesbarem JSON.
    case badResponse

    /// Nur fehlendes Internet trägt den zusätzlichen Hinweis zur online benötigten
    /// Xtream-Folgenliste. Timeouts, unerreichbare Wirte und Providerfehler behalten ihre
    /// allgemeine Fehlerführung — welche Codes dazuzählen, entscheidet allein
    /// `NoConnectionClassification` (Begründung der Menge dort).
    public var needsOfflineEpisodeGuidance: Bool {
        guard case let .network(code) = self else { return false }
        return NoConnectionClassification.indicatesNoConnection(code)
    }
}

/// Lädt Staffeln/Episoden einer Serie on-demand (kein Cache-Modell, siehe Design-Doc) —
/// Keychain-Payload → `XtreamClient` → `seriesInfo(seriesID:)`. Rein Xtream: M3U kennt keine
/// Serien.
///
/// **ADR 0002 — bewusst KEIN Logger in diesem Typ:** analog zu `StreamURLResolver` dürfen
/// Panel-URLs/Zugangsdaten nie geloggt werden, auch nicht in einer später erweiterten Zeile.
public struct SeriesEpisodeLoader: Sendable {
    private let transport: HTTPTransport
    private let store: any CredentialStoring

    public init(transport: HTTPTransport, store: any CredentialStoring) {
        self.transport = transport
        self.store = store
    }

    /// `seriesID` ist `CachedChannel.streamID` der Serien-Zeile (String(seriesID) aus B-113).
    public func loadSeriesInfo(seriesID: String, source: SourceSnapshot) async throws -> XtreamSeriesInfo {
        guard source.kind == .xtream else { throw SeriesLoadError.invalidSource }
        guard let numericSeriesID = Int(seriesID) else { throw SeriesLoadError.invalidSource }

        let client: XtreamClient
        do {
            client = try ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
        } catch XtreamAccessError.missingCredential {
            throw SeriesLoadError.missingCredential
        } catch {
            throw SeriesLoadError.invalidSource
        }

        do {
            return try await client.seriesInfo(seriesID: numericSeriesID)
        } catch let error as XtreamError {
            throw mapped(error)
        } catch {
            throw SeriesLoadError.badResponse
        }
    }

    private func mapped(_ error: XtreamError) -> SeriesLoadError {
        switch error {
        case .authFailed, .accountExpired, .loginNotAccepted, .decoding:
            return .badResponse
        case .transport(let underlying):
            // Nur der sanitierte URLError-Code weiterreichen — der rohe Fehler kann die
            // Panel-URL (inkl. Zugangsdaten) im userInfo tragen.
            return .network((underlying as? URLError)?.code)
        case .invalidURL:
            return .invalidSource
        }
    }
}
