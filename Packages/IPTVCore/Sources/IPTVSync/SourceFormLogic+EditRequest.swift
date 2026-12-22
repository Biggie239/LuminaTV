import Foundation
import IPTVModels

/// **Die Aufträge des M3U-Formulars an den Schreibtrichter als reine Funktionen** (B-905 PR 6d, Plan
/// §24.7). Hier steht, was „Sichern“ im Formular „Quelle hinzufügen/bearbeiten“ dem Trichter übergibt —
/// vorher stand es verstreut in `SourceEditView+Actions`. Mit dem Parameter `epgSourcesOffered` (Muster
/// `parentalControlOffered`; in der App `EPGSourcesReleaseGate.isOfferedInThisBuild`) ist der Unterschied
/// zwischen „geschlossen“ und „offen“ an genau einer Stelle prüfbar.
///
/// - **Geschlossen:** exakt die Werte, die das Formular vor PR 6d übergab (Test
///   `closedGateEditRequestMatchesTheBaseline`).
/// - **Offen:** Das Altfeld „XMLTV-Adresse“ gibt es im Formular nicht mehr. Der Auftrag fasst die
///   Nutzlast nur an, wenn sich die Playlist-Adresse ändert (oder die gespeicherte Nutzlast nicht
///   lesbar war); die Altadresse nimmt der Trichter dabei frisch gelesen mit
///   (`carryLegacyEPGAddress`), der Marker bleibt immer unberührt.
extension SourceFormLogic {
    /// Ob das Formular das Altfeld „XMLTV-Adresse“, dessen Probe, die Zeile „Programmführer“ und den
    /// Fehlt-auf-diesem-Gerät-Hinweis zeigt. Mit dem Freigabeschalter gehören sie zur Liste eigener
    /// EPG-Quellen und entfallen hier.
    public static func showsLegacyEPGField(epgSourcesOffered: Bool) -> Bool {
        !epgSourcesOffered
    }

    /// Ob die Eingabe im Altfeld im Hintergrund geprüft wird (`.task(id:)` am Formular). Offen läuft
    /// keine Probe (E14): Es gibt kein Feld, und das Formular darf nie eine Adresse abrufen.
    public static func probesLegacyEPGField(kind: SourceKind, epgSourcesOffered: Bool) -> Bool {
        kind == .m3uURL && showsLegacyEPGField(epgSourcesOffered: epgSourcesOffered)
    }

    /// Ob die Altadresse beim Laden einer bestehenden Quelle in das Formular übernommen wird. Offen
    /// bleibt sie außerhalb des Formulars: Nichts davon darf in einen Auftrag zurückfließen.
    public static func loadsLegacyEPGAddressIntoForm(epgSourcesOffered: Bool) -> Bool {
        showsLegacyEPGField(epgSourcesOffered: epgSourcesOffered)
    }

    /// Der Auftrag fürs Bearbeiten einer bestehenden Quelle.
    ///
    /// - Parameters:
    ///   - secret: die aus den Formularfeldern kodierten Zugangsdaten.
    ///   - loadedSecret: die beim Öffnen geladenen Bytes; `nil`, wenn sie nicht lesbar waren.
    public static func editRequest( // swiftlint:disable:this function_parameter_count
        id: UUID, displayName: String, kind: SourceKind, secret: Data, loadedSecret: Data?,
        epgSourcesOffered: Bool
    ) -> SourceEditRequest {
        guard epgSourcesOffered, kind == .m3uURL else {
            return SourceEditRequest(
                id: id, displayName: displayName,
                secret: secret != loadedSecret ? secret : nil,
                epgOverrideExpected: ProviderAccess.overrideExpected(secret: secret)
            )
        }
        // Offen (B-6, A-8): Verglichen wird die Playlist-Adresse, nicht die Bytes — ohne Altadresse im
        // Formular wären die neuen Bytes sonst bei jeder v2-Nutzlast „anders“ und jede Umbenennung
        // schriebe die Nutzlast. Nicht lesbar (nil) heißt: die eingegebenen Zugangsdaten schreiben.
        let unchanged = playlistAddress(in: loadedSecret).map { $0 == playlistAddress(in: secret) } ?? false
        return SourceEditRequest(
            id: id, displayName: displayName,
            secret: unchanged ? nil : secret,
            epgOverrideExpected: nil,
            carryLegacyEPGAddress: true
        )
    }

    private static func playlistAddress(in secret: Data?) -> String? {
        guard let secret, let payload = try? ProviderAccess.m3uPayload(secret: secret) else { return nil }
        return payload.playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Der Entwurf fürs Anlegen einer Quelle (nach der stillen Xtream-Hebung, `resolveForCreate`).
    public static func createDraft(
        kind: SourceKind, displayName: String, secret: Data, epgSourcesOffered: Bool
    ) -> SourceDraft {
        // Offen setzt das Anlegen nie einen Marker: Der Marker gehört zum Altfeld, das es hier nicht gibt.
        SourceDraft(
            kind: kind, displayName: displayName, secret: secret,
            epgOverrideExpected: epgSourcesOffered ? nil : ProviderAccess.overrideExpected(secret: secret)
        )
    }
}
