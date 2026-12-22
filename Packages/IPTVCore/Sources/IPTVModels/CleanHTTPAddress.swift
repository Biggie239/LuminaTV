import Foundation

/// **Die Adressregel für Senderlogos aus einer EPG-Datei** (B-904, Plan §2.2).
///
/// Die Adresse stammt aus einer fremden Datei, wird gespeichert und später abgerufen. Diese eine
/// reine Funktion entscheidet beim Sammeln (und ein zweites Mal vor jedem Abruf), ob sie in
/// Frage kommt. **Abgelehnt wird, nie bereinigt:** eine Adresse mit Nutzerinfo, Query oder
/// Fragment wird nicht „gesäubert", sondern verworfen (ADR 0002, Default-Deny; Nutzerentscheid
/// 2026-11-24).
///
/// **Bewusst eine eigene Regel und nicht die des Start-Bühnen-Speichers**
/// (`CatalogHeroPersistence.isCleanAddress`): Jener akzeptiert fehlende Adressen und prüft weder
/// Host noch Länge, und sein Verhalten darf sich nicht ändern.
///
/// **Bewusst getragenes Restrisiko (Nutzerentscheid 2026-11-24, ADR 0002):** Zugangsdaten **im
/// Pfad** (`http://host/<Nutzer>/<Passwort>/logo.png`) erkennt und filtert diese Regel nicht — der
/// Pfad wird unverändert übernommen. Und die gespeicherte Adresse liegt im lokalen Store, damit
/// im iOS-Geräte-Backup, wie bei den Anbieterlogos auch. Beides ist festgehalten, nicht
/// übersehen; ändern nur per neuer Entscheidung, nicht durch einen stillen Pfadfilter.
public enum CleanHTTPAddress {
    /// **Längste zugelassene Adresse in UTF-8-Bytes** (nicht in `String.count`). Die eine gemeinsame
    /// Grenze von Parser (`XMLTVParser.maxIconURLBytes`) und Adressprüfung.
    ///
    /// Bytes und nicht sichtbare Zeichen: Ein Zeichen (Graphem-Cluster) kann aus vielen Unicode-
    /// Skalaren bestehen (kombinierende Zeichen, Emoji-Folgen), `count` begrenzte also weder den
    /// Speicher je Adresse noch den des Sammlers. Mit der Bytegrenze ist der Sammler insgesamt
    /// gedeckelt: höchstens `epgChannelIconLimit` (50.000) Adressen zu je höchstens 512 Bytes
    /// (rund 25 MB Nutzlast), dazu die Kennungen (ebenfalls auf diese Bytezahl begrenzt).
    public static let maxUTF8Bytes = 512

    /// Die Adresse unverändert, wenn sie brauchbar ist, sonst `nil`.
    ///
    /// Brauchbar heißt: über `URLComponents` lesbar, Schema `http` oder `https` (Groß-/
    /// Kleinschreibung egal), Host nicht leer, weder Benutzer noch Passwort noch Query noch
    /// Fragment, höchstens `maxUTF8Bytes` UTF-8-Bytes. Port und IPv6-Host sind erlaubt.
    public static func sanitized(_ raw: String) -> String? {
        guard raw.utf8.count <= maxUTF8Bytes,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil
        else { return nil }
        return raw
    }
}
