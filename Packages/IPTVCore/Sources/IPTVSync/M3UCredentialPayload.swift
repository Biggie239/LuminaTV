import Foundation

/// Versionierte M3U-Zugangsdaten für die Ablage im `CredentialStoring` (unter `credentialRef`).
///
/// **v1** (Bestand): Die rohe Playlist-Adresse als UTF-8-Bytes — kein JSON.
/// **v2** (B-733): JSON mit `playlistURL` plus optionaler eigener XMLTV-Adresse. Erzeuger
/// schreiben v2 **nur**, wenn eine Übersteuerung gesetzt ist; ohne bleiben die v1-Bytes liegen,
/// damit ältere App-Stände die Quelle weiter lesen können.
///
/// Decoder-Regel (Positivliste): Nur bei positivem Beweis (`JSONDecoder` gelingt **und**
/// `version >= 2` **und** eine `playlistURL`, die dieselbe Regel wie der v1-Pfad erfüllt —
/// `URL(string:)` gelingt **und** `scheme != nil`) als v2 behandeln. Alles andere bleibt
/// der byte-identische v1-Pfad.
///
/// **Spätere Versionen:** Der Decoder akzeptiert `version >= 2`, solange `playlistURL`
/// dekodierbar bleibt; unbekannte Zusatzfelder ignoriert `JSONDecoder`. Eine spätere v3 darf
/// Felder ergänzen, solange sie `playlistURL`-Semantik hält. Will sie das nicht, muss sie die
/// Form so ändern, dass der v2-Decoder **laut** scheitert (nicht still Falsches liest).
public struct M3UCredentialPayload: Codable, Sendable, Equatable {
    public let version: Int
    public let playlistURL: String
    /// Eigene XMLTV-Adresse; `nil` = keine Übersteuerung.
    public let epgOverrideURL: String?

    public init(version: Int, playlistURL: String, epgOverrideURL: String?) {
        self.version = version
        self.playlistURL = playlistURL
        self.epgOverrideURL = epgOverrideURL
    }

    /// JSON-kodiert für die Ablage als `Data` im `CredentialStoring`.
    ///
    /// **`.sortedKeys` ist hier Pflicht, nicht Kosmetik** (belegt durch einen
    /// fehlgeschlagenen Rundlauf-Test: gleiche Länge, andere Bytes). Ohne feste Schlüsselreihenfolge
    /// liefert `JSONEncoder` für dieselbe Nutzlast unterschiedliche Bytes. Zwei Folgen:
    ///
    /// ① `SourceEditView.save()` entscheidet über `secret != originalSecretData`, ob der
    ///    Schlüsselbund überhaupt geschrieben wird. Ohne stabile Bytes schriebe jedes Speichern neu —
    ///    auch eine reine Namensänderung —, und auf iPhone/iPad löst jeder dieser Schreibvorgänge
    ///    einen iCloud-Keychain-Abgleich aus.
    /// ② Die Zusage „laden, unverändert wieder speichern, dieselben Bytes" wäre nicht haltbar und
    ///    damit auch nicht testbar.
    ///
    /// Bestandsdaten sind unberührt: Der Decoder liest jede Reihenfolge, nur das Schreiben wird
    /// festgelegt.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }

    /// Dekodiert einen zuvor mit `encoded()` gespeicherten Payload — ohne die v1-Erkennung.
    /// Aufrufer, die beide Formate verstehen müssen, gehen über `ProviderAccess.m3uPayload`.
    public static func decoded(from data: Data) throws -> M3UCredentialPayload {
        try JSONDecoder().decode(M3UCredentialPayload.self, from: data)
    }

    /// Baut die abzulegenden Secret-Bytes. **Schreibregel B-733:** v2 nur mit gesetzter,
    /// gueltiger Uebersteuerung; ohne bleiben die v1-URL-Bytes byte-identisch liegen, damit
    /// aeltere App-Staende unuebersteuerte Quellen weiter lesen (Nutzerentscheid F1 begrenzt die
    /// Bruchflaeche bewusst auf Quellen, die das Feature wirklich benutzen).
    ///
    /// Der Encoder wohnt hier und nicht in der Formularlogik, damit die Regel neben dem Typ
    /// steht, den sie erzeugt, und von der Paketsuite aus pruefbar ist.
    ///
    /// `nil` bedeutet "nicht ablegbar": leere Playlist-Adresse oder eine Uebersteuerung, die
    /// keine http/https-Adresse mit Host ist. Die Pruefung sitzt hier, weil das Formular sie ab
    /// PR 4 eingeben laesst — ein ungueltiger Wert darf nie in den Schluesselbund gelangen.
    public static func secretData(playlistURL: String, epgOverrideURL: String?) -> Data? {
        let playlist = playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playlist.isEmpty else { return nil }
        let override = epgOverrideURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !override.isEmpty else { return Data(playlist.utf8) }
        guard M3UEPGAddressResolution.validHTTPURL(override) != nil else { return nil }
        return try? M3UCredentialPayload(
            version: 2, playlistURL: playlist, epgOverrideURL: override
        ).encoded()
    }
}
