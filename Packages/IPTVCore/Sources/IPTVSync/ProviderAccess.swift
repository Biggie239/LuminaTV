import Foundation
import IPTVProviders

/// Geschlossenes Ergebnis des Xtream-Zugangs-Aufbaus — bewusst kein roher `Error`/Payload
/// (ADR 0002, Muster aus `ResolveError`/`SeriesLoadError`). Aufrufer mappen JEDEN Fall auf ihren
/// eigenen Domänen-Fehler; diese Typen selbst verlassen die jeweiligen Module nie unübersetzt.
public enum XtreamAccessError: Error, Sendable, Equatable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// **Das Secret war VORÜBERGEHEND nicht zu lesen** (B-746). Getrennt von `missingCredential`,
    /// weil die beiden verschiedene Antworten verdienen: Das eine ist ein Grund aufzugeben, das
    /// andere einer, es später erneut zu versuchen. Ein **dauerhafter** Lesefehler gehört
    /// ausdrücklich nicht hierher — er landet bei `missingCredential` und scheitert sichtbar.
    /// Der Status reist mit, damit die Diagnose ihn nennen kann (ADR 0002: nur der Code, nie ein
    /// Secret).
    case credentialUnavailable(OSStatus)
    /// Das geladene Secret ergibt keinen gültigen `XtreamCredentialPayload` (kaputtes/fremdes JSON).
    case invalidPayload
}

/// Geschlossenes Ergebnis der M3U-Playlist-Adress-Auflösung — analog zu `XtreamAccessError`.
public enum M3UAccessError: Error, Sendable, Equatable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// **Das Secret war VORÜBERGEHEND nicht zu lesen** (B-746, Begründung an
    /// `XtreamAccessError.credentialUnavailable`).
    case credentialUnavailable(OSStatus)
    /// Das geladene Secret ergibt weder eine gültige v2-Nutzlast noch (nach UTF-8 + Trim)
    /// eine v1-URL mit Schema.
    case invalidURL
}

/// Gemeinsamer Zugangs-Helfer: Keychain-Secret → Xtream-Client bzw. M3U-Playlist-URL. Bündelt den
/// `credentialRef → store.load → Decode`-Tanz, der bislang identisch in `StreamURLResolver`,
/// `SeriesEpisodeLoader`, `ConnectionTester`, `SourceImporter` (hier) und
/// `XtreamVODMetadataProvider` (IPTVMetadata) stand (B-210).
///
/// **Public**, weil `IPTVMetadata` (ein anderes Modul) mitliest. **Kein Logger, keine
/// URLs/Secrets in Fehler-Payloads** (ADR 0002) — dieselbe Disziplin wie in den Aufrufern.
/// Die kind-Prüfung (`.xtream`/`.m3uURL`/`.stalker`) bleibt bewusst bei den AUFRUFERN: sie
/// unterscheidet sich pro Stelle (z.B. `ConnectionTester` hat für `.stalker` einen eigenen
/// Ast, `SeriesEpisodeLoader` prüft vor dem credentialRef-Zugriff).
public enum ProviderAccess {
    /// Baut einen `XtreamClient` aus dem Secret der Quelle (Standardfall: `credentialRef` →
    /// `store.load` → Decode). Fehlt der `credentialRef` oder ist das Secret im Store nicht
    /// auffindbar, ist das Ergebnis `missingCredential` — unabhängig davon, welcher der beiden
    /// Fälle konkret zutrifft (identisch zum bisherigen Verhalten aller Aufrufer).
    public static func xtreamClient(
        source: SourceSnapshot,
        store: any CredentialStoring,
        transport: HTTPTransport
    ) throws(XtreamAccessError) -> XtreamClient {
        guard let credentialRef = source.credentialRef else { throw .missingCredential }
        let secret: Data
        do {
            secret = try store.load(credentialRef: credentialRef)
        } catch let KeychainCredentialStoreError.unavailable(status) {
            // B-746: Der Schlüsselbund hat vorübergehend nicht geantwortet. Daraus „Zugangsdaten
            // fehlen" zu machen wäre eine Behauptung über etwas, das diese Stelle gar nicht
            // gesehen hat. Ein DAUERHAFTER Lesefehler geht bewusst in den Zweig darunter.
            throw .credentialUnavailable(status)
        } catch {
            throw .missingCredential
        }
        return try xtreamClient(secret: secret, transport: transport)
    }

    /// Baut einen `XtreamClient` direkt aus einem bereits vorliegenden Secret — für Stellen, die
    /// (noch) keinen `credentialRef`/Store-Umweg haben, z.B. `ConnectionTester` beim Prüfen eines
    /// gerade eingegebenen, noch nicht gespeicherten Secrets.
    public static func xtreamClient(
        secret: Data,
        transport: HTTPTransport
    ) throws(XtreamAccessError) -> XtreamClient {
        let payload: XtreamCredentialPayload
        do {
            payload = try XtreamCredentialPayload.decoded(from: secret)
        } catch {
            throw .invalidPayload
        }
        return XtreamClient(
            host: payload.host,
            port: payload.port,
            username: payload.username,
            password: payload.password,
            transport: transport,
            https: payload.https
        )
    }

    /// Löst die M3U-Playlist-Adresse der Quelle auf (Standardfall: `credentialRef` →
    /// `store.load` → `m3uPayload` → URL). Fehlt der `credentialRef` oder ist das Secret im
    /// Store nicht auffindbar, ist das Ergebnis `missingCredential`.
    public static func m3uPlaylistURL(
        source: SourceSnapshot,
        store: any CredentialStoring
    ) throws(M3UAccessError) -> URL {
        let payload = try m3uPayload(source: source, store: store)
        guard let url = URL(string: payload.playlistURL), url.scheme != nil else {
            throw .invalidURL
        }
        return url
    }

    /// Ob `secret` — die tatsächlich abzulegenden bzw. abgelegten Bytes — eine gültige XMLTV-
    /// Übersteuerung trägt. Grundlage für den B-733-Marker (`Source.epgOverrideSetAt`): bewusst
    /// aus den ECHTEN Secret-Bytes abgeleitet statt aus dem rohen Formularfeld, damit der Marker
    /// nie von dem abweichen kann, was tatsächlich im Schlüsselbund liegt (Arbeitsliste PR 4,
    /// Punkt 3) — und ein Typwechsel M3U → Xtream nie einen Marker hinterlässt, weil ein
    /// Xtream-Secret hier strukturell nie als M3U-Nutzlast decodiert (Punkt 6).
    public static func overrideExpected(secret: Data?) -> Bool {
        guard let secret, let payload = try? m3uPayload(secret: secret) else { return false }
        return payload.epgOverrideURL != nil
    }

    /// Liest die versionierte M3U-Nutzlast der Quelle (`credentialRef` → Store → `m3uPayload`).
    public static func m3uPayload(
        source: SourceSnapshot,
        store: any CredentialStoring
    ) throws(M3UAccessError) -> M3UCredentialPayload {
        guard let credentialRef = source.credentialRef else { throw .missingCredential }
        let secret: Data
        do {
            secret = try store.load(credentialRef: credentialRef)
        } catch let KeychainCredentialStoreError.unavailable(status) {
            // B-746, Begründung am Xtream-Zweig — dieselbe Unterscheidung, damit die beiden
            // Anbieterwege nicht auseinanderlaufen.
            throw .credentialUnavailable(status)
        } catch {
            throw .missingCredential
        }
        return try m3uPayload(secret: secret)
    }

    /// Löst die M3U-Playlist-Adresse direkt aus einem bereits vorliegenden Secret auf — für
    /// `ConnectionTester`, der ein noch nicht gespeichertes Secret prüft. Nur die generische
    /// Schema-Prüfung (`scheme != nil`) — striktere Schema-Filter (z.B. nur http/https) bleiben
    /// beim jeweiligen Aufrufer, falls er sie bisher hatte.
    public static func m3uPlaylistURL(secret: Data) throws(M3UAccessError) -> URL {
        let payload = try m3uPayload(secret: secret)
        guard let url = URL(string: payload.playlistURL), url.scheme != nil else {
            throw .invalidURL
        }
        return url
    }

    /// Liest die versionierte M3U-Nutzlast. v2 nur bei positivem Beweis (JSON, `version >= 2`,
    /// `playlistURL` mit derselben Regel wie der v1-Pfad geprüft); sonst der byte-identische
    /// v1-Pfad (UTF-8 → Trim → URL). Beide Pfade geben damit dieselbe Zusage: eine URL mit Schema,
    /// nicht nur „nicht leer" (Arbeitsliste PR 1, Punkt 3). Stellen, die die Übersteuerung
    /// brauchen, lesen `epgOverrideURL` hier — `m3uPlaylistURL` liefert bewusst weiter nur die
    /// Playlist-Adresse.
    ///
    /// **Rückgabewert trägt Zugangsdaten** (Playlist-Adresse kann Benutzername/Passwort in Query-
    /// Parametern tragen) — nie protokollieren, nie roh in Fehlertexten oder Anzeigen weiterreichen
    /// (ADR 0002).
    public static func m3uPayload(secret: Data) throws(M3UAccessError) -> M3UCredentialPayload {
        if let payload = recognizedV2Payload(from: secret) {
            return payload
        }
        guard let raw = String(data: secret, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw), url.scheme != nil else {
            throw .invalidURL
        }
        return M3UCredentialPayload(version: 1, playlistURL: raw, epgOverrideURL: nil)
    }

    /// B-765: Ob `host`/`port`/`https` — die strukturiert abgelegten Bestandteile eines
    /// Xtream-Secrets — dieselbe Schema-Prüfung bestehen wie eine M3U-/EPG-Adresse. Xtream trennt
    /// Schema (das `https`-Flag), Host und Port bereits im Payload; hier nur die Rekombination zu
    /// einer URL-Zeichenkette, damit `M3UEPGAddressResolution.validHTTPURL` — dieselbe EINE
    /// Kern-Regel wie bei Formular, M3U-Import und Kopplungs-Empfang — auch hier entscheidet,
    /// statt einer zweiten, eigenen Xtream-Regel. Ein leerer oder strukturell kaputter Host (z.B.
    /// mit `/` oder Leerzeichen) lässt `URLComponents.url` scheitern und gilt damit als ungültig.
    public static func isValidXtreamServerAddress(host: String, port: Int, https: Bool) -> Bool {
        var components = URLComponents()
        components.scheme = https ? "https" : "http"
        components.host = host
        components.port = port
        guard let url = components.url else { return false }
        return M3UEPGAddressResolution.validHTTPURL(url.absoluteString) != nil
    }

    /// Positivliste: nur bei gelungenem JSON **und** `version >= 2` **und** einer Playlist-URL,
    /// die dieselbe Regel wie der v1-Pfad erfüllt (`URL(string:)` gelingt **und** `scheme != nil`),
    /// als v2 behandeln. Arbeitsliste PR 1, Punkt 3: `m3uPayload` gab auf dem v2-Pfad vorher nur
    /// „nicht leer" als Zusage, schwächer als der v1-Pfad — die drei UI-Aufrufer kennen das Format
    /// aber nicht, auf das sie treffen, und verließen sich unwissentlich auf die schwächere Zusage.
    /// Ein JSON, das mit `{` beginnt, aber `version`, eine gültige `playlistURL` oder beides nicht
    /// erfüllt, fällt jetzt in den v1-Pfad und scheitert dort laut — genau das, was die Versionsregel
    /// am Typ verlangt (kein stilles Lesen einer halb gültigen Nutzlast).
    private static func recognizedV2Payload(from secret: Data) -> M3UCredentialPayload? {
        guard let decoded = try? M3UCredentialPayload.decoded(from: secret),
              decoded.version >= 2 else {
            return nil
        }
        let playlist = decoded.playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: playlist), url.scheme != nil else { return nil }
        let trimmedOverride = decoded.epgOverrideURL?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let override = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        return M3UCredentialPayload(
            version: decoded.version,
            playlistURL: playlist,
            epgOverrideURL: override
        )
    }
}
