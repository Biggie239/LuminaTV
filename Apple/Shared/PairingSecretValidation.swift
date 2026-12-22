import Foundation
import IPTVModels
import IPTVSync
import IPTVPairing

/// B-765 / B-905 PR 8 (Vertrauensgrenze, Kopplungs-Empfang, Plan §7.5, §8 Nr. 14):
/// gemeinsame Prüfung für JEDES Secret, das per Kopplung empfangen wurde — über alle drei
/// Empfangspfade (`CredentialPairingStore.store`, `TVSourceDetailScreen+Zugang.receiveCredential`,
/// `TVDraftReceiveScreen.handleSourceDraft`). Die erwartete Art folgt immer aus dem Ziel
/// (`PairingTargetKind`), nie aus den empfangenen Bytes.
enum PairingSecretValidation {
    /// Ordnet einer Playlist-Quellart ihr Kopplungsziel zu (`.stalker` wird nicht gekoppelt).
    static func targetKind(for sourceKind: SourceKind) -> PairingTargetKind? {
        switch sourceKind {
        case .m3uURL: .m3uPlaylist
        case .xtream: .xtreamPlaylist
        case .stalker: nil
        }
    }

    /// Zieltypisierte Prüfung für alle drei Zielarten (B-905 PR 8):
    /// - `.epgSource`: reine http/https-URL als UTF-8-Klartext; JSON (`{…}`, `[…]`, Xtream, M3U-v2) wird abgelehnt.
    /// - `.m3uPlaylist`: M3U-Nutzlast mit gültiger http/https-Playlist-URL; Xtream-JSON wird abgelehnt.
    /// - `.xtreamPlaylist`: Xtream-JSON mit gültiger Serveradresse; reine URLs und M3U-JSON werden abgelehnt.
    static func isValidSecret(_ secret: Data, for kind: PairingTargetKind) -> Bool {
        switch kind {
        case .epgSource:
            guard let raw = String(data: secret, encoding: .utf8) else { return false }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.hasPrefix("{"), !trimmed.hasPrefix("[") else { return false }
            return EPGFeedAddress.validated(trimmed) != nil
        case .m3uPlaylist:
            guard (try? XtreamCredentialPayload.decoded(from: secret)) == nil else { return false }
            guard let m3u = try? ProviderAccess.m3uPayload(secret: secret) else { return false }
            return M3UEPGAddressResolution.validHTTPURL(m3u.playlistURL) != nil
        case .xtreamPlaylist:
            guard let xtream = try? XtreamCredentialPayload.decoded(from: secret) else { return false }
            return ProviderAccess.isValidXtreamServerAddress(host: xtream.host, port: xtream.port, https: xtream.https)
        }
    }

    /// Bestands-Helfer für Aufrufer/Tests ohne Zielart: akzeptiert eine gültige Xtream- oder M3U-Playlist.
    static func isValidAddress(_ secret: Data) -> Bool {
        isValidSecret(secret, for: .xtreamPlaylist) || isValidSecret(secret, for: .m3uPlaylist)
    }

    /// B-905 PR 8: Gemeinsamer, direkt prüfbarer Kern für den Einzelempfang einer bestehenden
    /// Quelle (`TVSourceDetailScreen+Zugang.receiveCredential`). Prüft vor dem Trichter gegen `source.kind`
    /// und bereinigt bei offenem Schalter eine mitgelieferte M3U-XMLTV-Altadresse (AT-1).
    static func preparedExistingSourceSecret(
        _ payload: PairingDraftPayload,
        sourceKind: SourceKind,
        epgSourcesOffered: Bool
    ) throws -> Data {
        guard let targetKind = targetKind(for: sourceKind),
              isValidSecret(payload.secret, for: targetKind) else {
            throw InvalidAddress()
        }
        return sourceKind == .m3uURL
            ? EPGSourceTVRules.sanitizedM3USecretForTVCreate(payload.secret, epgSourcesOffered: epgSourcesOffered)
            : payload.secret
    }

    /// B-905 PR 8: Gemeinsamer, direkt prüfbarer Kern für den Entwurfsempfang (`TVDraftReceiveScreen`,
    /// Neuanlage und Neuversuch nach Fehlimport). Prüft die Nutzlast vor jeder Umwandlung oder Mutation gegen
    /// die gewählte Entwurfsart und wendet Xtream-Aufstufung bzw. AT-1-Bereinigung an.
    static func validatedSourceDraft(
        from payload: PairingDraftPayload,
        epgSourcesOffered: Bool
    ) throws -> SourceDraft? {
        let sourceKind: SourceKind
        switch payload.kind {
        case .m3u: sourceKind = .m3uURL
        case .xtream: sourceKind = .xtream
        case .tmdbKey, .mdblistKey: return nil
        }
        guard let targetKind = targetKind(for: sourceKind),
              isValidSecret(payload.secret, for: targetKind) else {
            throw InvalidAddress()
        }
        if sourceKind == .m3uURL,
           let promoted = SourceFormLogic.promotedXtreamCreate(fromM3USecret: payload.secret) {
            return SourceDraft(kind: promoted.kind, displayName: payload.displayName, secret: promoted.secret)
        }
        let secret = sourceKind == .m3uURL
            ? EPGSourceTVRules.sanitizedM3USecretForTVCreate(payload.secret, epgSourcesOffered: epgSourcesOffered)
            : payload.secret
        return SourceDraft(kind: sourceKind, displayName: payload.displayName, secret: secret)
    }

    /// Marker-Fehler für Aufrufer, deren einziger Rückkanal ein `throw` ist (die beiden
    /// Einzelempfangs-Pfade auf tvOS — `async throws -> Void`, keine zweite Rückgabe wie
    /// `CredentialPairingStore.store`s `PairingReport`). Trägt bewusst KEINE eigene Nachricht:
    /// Aufrufer reichen ihn durch denselben Fehlerpfad wie einen echten Keychain-Schreibfehler
    /// (`SourceFormLogic.errorDescription(for:)` kennt ihn nicht und fällt auf die immer gleiche
    /// generische Fallback-Meldung zurück) — kein neuer Text, kein neuer UI-Zustand.
    struct InvalidAddress: Error {}
}
