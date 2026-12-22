import Foundation
import IPTVModels
import IPTVProviders
import IPTVSync

/// Lädt Film-Metadaten on-demand — Keychain-Payload → `XtreamClient` → `vodInfo(vodID:)`.
/// Ablauf und Fehler-Mapping 1:1 nach `SeriesEpisodeLoader` (IPTVSync).
///
/// **ADR 0002 — bewusst KEIN Logger in diesem Typ:** Panel-URLs/Zugangsdaten dürfen nie
/// geloggt werden.
public struct XtreamVODMetadataProvider: MetadataProvider {
    private let transport: HTTPTransport
    private let store: any CredentialStoring

    public init(transport: HTTPTransport, store: any CredentialStoring) {
        self.transport = transport
        self.store = store
    }

    /// `streamID` ist `CachedChannel.streamID` der VOD-Zeile (String(streamID) aus B-110-Mapping).
    public func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        guard source.kind == .xtream else { throw MetadataError.invalidSource }
        guard let numericStreamID = Int(streamID) else { throw MetadataError.invalidSource }

        let client: XtreamClient
        do {
            client = try ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
        } catch XtreamAccessError.missingCredential {
            throw MetadataError.missingCredential
        } catch {
            throw MetadataError.invalidSource
        }

        do {
            let info = try await client.vodInfo(vodID: numericStreamID)
            return mapped(info)
        } catch let error as XtreamError {
            throw mapped(error)
        } catch {
            throw MetadataError.badResponse
        }
    }

    private func mapped(_ error: XtreamError) -> MetadataError {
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

    private func mapped(_ info: XtreamVODInfo) -> ItemMetadata {
        let detail = info.info
        let posterURL = nonEmpty(detail?.movieImage) ?? nonEmpty(detail?.coverBig)
        return ItemMetadata(
            title: nonEmpty(detail?.name),
            posterURL: posterURL,
            plot: nonEmpty(detail?.plot),
            year: year(fromReleaseDate: detail?.releaseDate),
            rating: ProviderRating.normalized(detail?.rating),
            genre: nonEmpty(detail?.genre),
            durationSeconds: detail?.durationSecs,
            tmdbID: detail?.tmdbID,
            cast: nonEmpty(detail?.cast) ?? nonEmpty(detail?.actors),
            director: nonEmpty(detail?.director),
            providerBackdropURL: detail?.backdropURL
        )
    }

    /// Leere Strings (Panels senden oft `""` statt das Feld wegzulassen) als `nil` behandeln.
    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    /// Extrahiert das Jahr aus einem `releasedate`-Feld wie „2019-05-01". Kein Regex nötig —
    /// die ersten vier Zeichen genügen; Unsinn/leerer String liefert `nil` statt zu werfen.
    private func year(fromReleaseDate releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return Int(releaseDate.prefix(4))
    }
}
