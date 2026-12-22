import Foundation
import IPTVModels

extension SourceImporter {
    /// Die **jetzige** Playlist-Identität einer Quelle aus dem Zugangsspeicher: der Abdruck der Adresse,
    /// derselbe Wert, den der Import beim Abruf bildet (`ImportMapping.stableDigest`). Eine nicht lesbare
    /// Nutzlast ist `.unreadable` — nie „Kopf fehlt“.
    func currentPlaylistIdentity(_ source: SourceSnapshot) -> PlaylistIdentity {
        guard let (_, url) = try? loadM3UAccess(source) else { return .unreadable }
        return .current(digest: ImportMapping.stableDigest(url.absoluteString))
    }

    /// Der getorte Start der M3U-EPG-Stufe (B-905 PR 5a): siehe
    /// `ChannelCacheRepository.beginM3UEPGStage`. **Abbruch und Reset laufen durch** (`ActivityQuiesced` wird
    /// nie verschluckt); jeder andere Fehler ist ein überholter Lauf ohne Schreiben und wird ohne Adresse
    /// protokolliert (nur Typ, Domäne, Code).
    func startM3UEPG(_ request: M3UEPGStageRequest) async throws -> M3UEPGStart {
        let source = request.source
        let input = M3UEPGStartInput(
            customAddress: request.customAddress, overrideExpected: request.overrideExpected,
            rawHeaderValue: request.rawEPGAddress, playlistURL: request.playlistURL,
            playlistDigest: request.playlistDigest,
            headerTicket: request.headerTicket ?? EPGHeaderLedger.issueTicket()
        )
        do {
            return try await cache.beginM3UEPGStage(
                sourceID: source.id, input: input, identity: { [self] in currentPlaylistIdentity(source) }
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let quiesced as ActivityQuiesced {
            throw quiesced
        } catch {
            logQuietFailure(error, "epg-m3u-start")
            return .superseded
        }
    }
}
