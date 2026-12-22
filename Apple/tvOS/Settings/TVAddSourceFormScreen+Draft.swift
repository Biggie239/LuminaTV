import Foundation
import IPTVModels
import IPTVSync
import IPTVPairing

// MARK: - Task 6 Einsprungpunkt (iPhone-Draft-Übertragung)
//
// Eigene Datei statt einer wachsenden Erweiterung von `TVAddSourceFormScreen.swift` — dieselbe
// file_length-Aufteilung wie im App-Bestand (`SourceEditView`/`HomeScreen`-Familien: Screen hier,
// Formular-/Actions-Logik dort, reine strukturelle Trennung, keine Verhaltensänderung). `sourceKind
// (for:)`/`draftFields(from:)` sind deshalb Modul-sichtbar (kein Zugriffsmodifikator) statt
// `fileprivate` — `iPhoneCardSlot` in `TVAddSourceFormScreen.swift` ruft sie auf.

/// Gebündelte Zugangsfeld-Werte für `applyDraft(...)` — deckt GENAU die Felder ab, die
/// `SourceFormLogic.encodeSecret` je `SourceKind` tatsächlich verwendet (M3U: `playlistURL`;
/// Xtream: `serverURL`/`username`/`password`). Die eigene XMLTV-Adresse reist in der v2-
/// Secret-Nutzlast (`M3UCredentialPayload`); das Draft-Struct bekommt das Feld erst in B-733
/// PR 4. `draftFields(from:)` liest die Playlist-URL bereits über den zentralen Decoder,
/// damit eine empfangene v2-Nutzlast nicht als JSON im Playlist-Feld landet.
struct SourceFormDraftFields {
    var playlistURL = ""
    var epgOverrideURL = ""
    /// PR 5: `epgOverrideURL == ""` ist zweideutig — dasselbe Signal trägt sowohl ein
    /// nicht-dekodierbares Secret (Felder bleiben leer, s. `draftFields(from:)`) als auch eine
    /// ERFOLGREICH gelesene v1-Nutzlast ohne eigene Adresse. Nur dieses Flag unterscheidet die
    /// beiden Fälle für `applyDraft(...)`: `true` heißt „die M3U-Nutzlast wurde dekodiert, der
    /// Wert von `epgOverrideURL` ist verbindlich (auch wenn leer)".
    var epgOverrideURLDecoded = false
    var serverURL = ""
    var username = ""
    var password = ""
}

extension TVAddSourceFormScreen {
    /// Einsprungpunkt für Task 6 (iPhone-Draft-Übertragung, Pairing v2): befüllt die Formularfelder
    /// LIVE aus einem am iPhone eingegebenen Entwurf, während dieser Screen sichtbar bleibt (Muster
    /// `CredentialPairingReceiveView`). `kind` muss mit dem `kind` DIESES Screens übereinstimmen —
    /// ein Entwurf für den jeweils anderen Typ wird ignoriert (3a legt den Typ bereits VOR diesem
    /// Screen fest, ein Kind-Wechsel mitten im Formular ist nicht vorgesehen). `iPhoneCardSlot`
    /// (`TVAddSourceFormScreen.swift`) ruft dies bei jedem empfangenen Draft-Update auf.
    ///
    /// „Leerstring-Überschreiber": `draftFields(from:)` liefert bei einem
    /// nicht-dekodierbaren Xtream-Secret bewusst LEERE Felder statt zu crashen (s. dortige Doku) —
    /// ein bedingungsloses Schreiben hätte dann eine bereits valide manuelle Eingabe mit Leerstrings
    /// überschrieben. Jeder Feldwert wird deshalb NUR geschrieben, wenn der Draft dafür einen
    /// NICHT-leeren Wert liefert; ein leeres Draft-Feld lässt den bisherigen Formularstand
    /// unangetastet (kein Überschreiben mit `""`).
    ///
    /// PR 5: Für `epgOverrideURL` gilt diese Regel NICHT unverändert — sie ist für
    /// Dekodier-FEHLER gedacht, aber eine erfolgreich gelesene v1-Nutzlast hat ebenfalls
    /// `epgOverrideURL == ""` (kein Fehler, sondern „keine eigene Adresse gesetzt"). Ohne
    /// Unterscheidung ließe ein zweiter Draft OHNE Übersteuerung die Adresse eines vorherigen
    /// Drafts MIT Übersteuerung stehen — Playlist käme dann von Quelle B, XMLTV bliebe von
    /// Quelle A. `epgOverrideURLDecoded` trägt das fehlende Signal: gesetzt, sobald die
    /// M3U-Nutzlast erfolgreich dekodiert wurde, unabhängig vom Inhalt — dann gilt der Wert
    /// immer, auch leer. Nur bei echtem Dekodier-Fehler bleibt das Feld unangetastet.
    func applyDraft(kind draftKind: SourceKind, displayName draftDisplayName: String, secretFields: SourceFormDraftFields) {
        guard draftKind == kind else { return }
        if !draftDisplayName.isEmpty {
            displayName = draftDisplayName
        }
        switch kind {
        case .m3uURL:
            if !secretFields.playlistURL.isEmpty {
                playlistURL = secretFields.playlistURL
            }
            if secretFields.epgOverrideURLDecoded {
                epgOverrideURL = EPGSourceTVRules.effectiveCreateEPGOverride(
                    secretFields.epgOverrideURL, epgSourcesOffered: epgSourcesOffered
                )
            }
        case .xtream:
            if !secretFields.serverURL.isEmpty {
                serverURL = secretFields.serverURL
            }
            if !secretFields.username.isEmpty {
                username = secretFields.username
            }
            if !secretFields.password.isEmpty {
                password = secretFields.password
            }
        case .stalker:
            break
        }
    }

    /// `PairingDraftKind` (Package, kennt `SourceKind` nicht — Modul-Grenze) → `SourceKind`
    /// (App-Ebene). `.tmdbKey` liefert `nil` — für diese Karte unerreichbar (`TVPairingEntryCard.
    /// Mode.sourceKind` fordert nur `.m3u`/`.xtream` an).
    static func sourceKind(for draftKind: PairingDraftKind) -> SourceKind? {
        switch draftKind {
        case .m3u: .m3uURL
        case .xtream: .xtream
        case .tmdbKey, .mdblistKey: nil
        }
    }

    /// Übersetzt eine empfangene `PairingDraftPayload` in `SourceFormDraftFields` — `secret` liegt
    /// im Bestandsformat (M3U: v1-URL-Bytes oder v2-`M3UCredentialPayload`; Xtream: JSON-
    /// `XtreamCredentialPayload`, s. `SourceFormLogic.encodeSecret`-Doku). Ein nicht dekodierbares
    /// Secret lässt die Felder leer statt zu crashen — `applyDraft(...)` überschreibt damit
    /// (s. dort) KEINE bereits vorhandene manuelle Eingabe. Ausnahme:
    /// `epgOverrideURLDecoded` markiert eine erfolgreich dekodierte M3U-Nutzlast unabhängig vom
    /// Inhalt — dort gilt der Wert (auch leer) IMMER, s. `SourceFormDraftFields`-Doku.
    static func draftFields(from payload: PairingDraftPayload) -> SourceFormDraftFields {
        var fields = SourceFormDraftFields()
        switch payload.kind {
        case .m3u:
            if let payload = try? ProviderAccess.m3uPayload(secret: payload.secret) {
                fields.playlistURL = payload.playlistURL
                fields.epgOverrideURL = payload.epgOverrideURL ?? ""
                fields.epgOverrideURLDecoded = true
            }
        case .xtream:
            if let credentials = try? XtreamCredentialPayload.decoded(from: payload.secret) {
                let scheme = credentials.https ? "https" : "http"
                fields.serverURL = "\(scheme)://\(credentials.host):\(credentials.port)"
                fields.username = credentials.username
                fields.password = credentials.password
            }
        case .tmdbKey, .mdblistKey:
            break // Unerreichbar, s. `sourceKind(for:)`-Doku.
        }
        return fields
    }
}
