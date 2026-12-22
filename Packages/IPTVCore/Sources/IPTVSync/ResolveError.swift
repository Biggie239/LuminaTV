import Foundation

/// Geschlossenes Ergebnis der Laufzeit-URL-Auflösung — bewusst KEIN roher `Error`/URL-Payload
/// (siehe `ImportError.network`): `URLError` trägt
/// die fehlgeschlagene URL (ggf. mit Credentials) im `userInfo`, die aufgelöste Xtream-/M3U-URL
/// selbst darf laut ADR 0002 niemals
/// nach außen dringen.
///
/// **Eigene Datei seit B-746 PR 1** — nicht aus Ordnungsliebe: `StreamURLResolver.swift` stand
/// exakt auf der 400-Zeilen-Schwelle, und der neue Fall hätte sie gerissen. Der Typ ist ohnehin
/// die öffentliche Antwort mehrerer Aufrufer und nicht Innenleben des Resolvers.
public enum ResolveError: Error, Sendable, Equatable {
    /// Kein `credentialRef` an der Quelle oder das Secret ist im `CredentialStoring` nicht auffindbar.
    case missingCredential
    /// **Das Secret war VORÜBERGEHEND nicht zu lesen** (B-746). Der Unterschied zu
    /// `missingCredential` entscheidet über das Schicksal einer Zeile: Bei gesperrtem Gerät gibt
    /// der Schlüsselbund nichts heraus, und wer daraus „die Zugangsdaten fehlen" macht, beerdigt
    /// jeden neu startenden Download, obwohl das Secret unversehrt an seinem Platz liegt. Ein
    /// **dauerhafter** Lesefehler gehört nicht hierher — er scheitert weiterhin sichtbar. Messung
    /// und Folgen in `DownloadCredentialUnavailableTests`.
    ///
    /// Der `OSStatus` reist bis in die Diagnose mit; er trägt kein Secret (ADR 0002) und ist der
    /// einzige Weg, die bei der Messung offen gebliebene Frage zu beantworten, welchen Status ein
    /// gesperrtes Gerät tatsächlich liefert.
    case credentialUnavailable(OSStatus)
    /// Payload/Quelle unbrauchbar (kaputtes Xtream-Secret, ungültige streamID, kaputte M3U-Playlist-URL, `.stalker`).
    case invalidSource
    /// `.series`-Kanäle: Episoden-Auswahl kommt mit einem eigenen Increment, noch kein Direkt-Play.
    case unsupportedKind
    /// M3U-Digest-Match erfolglos — auch nach genau einem Refetch der Playlist.
    case channelNotFound
    /// Transport-/Netzwerkfehler beim Laden der M3U-Playlist. Nur der sanitierte Code, nie der rohe Fehler.
    case network(URLError.Code?)
}
