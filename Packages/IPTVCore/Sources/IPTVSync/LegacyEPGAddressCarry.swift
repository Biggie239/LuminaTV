import Foundation

/// **Die Altadresse wandert beim Sichern in die neue Nutzlast** (B-905 PR 4, Plan §5.4, A27).
///
/// Ändert der Nutzer die Playlist-Adresse, schreibt das Formular eine neue Nutzlast. Bisher baute es sie
/// aus dem Stand, den es beim **Öffnen** geladen hatte; kam die Altadresse zwischendurch aus iCloud neu
/// an, hätte das Sichern sie überschrieben. Mit dieser Funktion nimmt der Trichter die Altadresse aus der
/// **gerade gespeicherten** Nutzlast — im Tor, vor dem Schreiben.
///
/// Rein: kein Zugangsspeicher, keine Uhr. Fehlt die gespeicherte Nutzlast (Zugangsdaten werden neu
/// eingegeben, weil sie fehlt), ist sie keine M3U-Nutzlast oder trägt sie keine Altadresse, bleibt es bei
/// dem, was eingegeben wurde. Auch ein Xtream-Secret läuft unverändert durch.
enum LegacyEPGAddressCarry {
    static func merging(_ newSecret: Data, over storedSecret: Data?) -> Data {
        guard let storedSecret,
              let stored = try? ProviderAccess.m3uPayload(secret: storedSecret),
              let legacy = stored.epgOverrideURL,
              let incoming = try? ProviderAccess.m3uPayload(secret: newSecret),
              let merged = try? M3UCredentialPayload(
                  version: 2, playlistURL: incoming.playlistURL, epgOverrideURL: legacy
              ).encoded()
        else { return newSecret }
        return merged
    }
}
