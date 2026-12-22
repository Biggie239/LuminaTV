import Foundation
import IPTVModels

/// Reine Formular-Helfer für „Quelle hinzufügen"/„Quelle bearbeiten" — extrahiert aus
/// `SourceEditView+Actions.swift` (B-525 Task 5), damit der neue tvOS-Flow
/// (`TVAddSourceFormScreen`) exakt dieselbe Validierung/Kodierung nutzt wie das bestehende
/// iOS/iPadOS-Formular, ohne die Logik zu duplizieren. `SourceEditView+Actions` delegiert seither
/// an diese Typen — reine strukturelle Verschiebung, KEINE Verhaltensänderung (iOS-Build ist der
/// Regressionscheck dafür).
///
/// Bewusst zustandslos (nur `static func`s über explizit übergebene Werte) — weder tvOS noch iOS
/// müssen dafür ein gemeinsames Objekt/`@State` teilen, jede Seite hält ihre Formularfelder selbst.
///
/// B-765: von `Apple/Shared` hierher verschoben (`git mv`, Historie bleibt erhalten) — reine
/// Ortsänderung, KEIN Verhaltenswechsel. Grund: `SourceImporter` (Import) und
/// `CredentialPairingStore` (Kopplungs-Empfang) brauchen dieselbe Adress-Prüfung wie das Formular,
/// können aber keine App-Schicht importieren. `isValidHTTPURL` bleibt der dünne, öffentliche
/// Durchstich auf die eine Kern-Regel (`M3UEPGAddressResolution.validHTTPURL`) — Formular, Import
/// und Kopplungs-Empfang rufen ab jetzt exakt dieselbe Funktion.
public enum SourceFormLogic {
    /// Prüft, ob `raw` eine absolute HTTP(S)-URL mit Host ist.
    ///
    /// PR 5: delegiert an `M3UEPGAddressResolution.validHTTPURL` — dieselbe Prüfung,
    /// die auch `M3UCredentialPayload.secretData` (Encoder) und `EPGAddressProbe` (Netzprüfung)
    /// verwenden. Vorher hatte diese Funktion eine eigene, leichter zufriedene Fassung
    /// (`url.host != nil`); Begründung für die jetzt gemeinsame, strengere Kern-Regel steht dort.
    public static func isValidHTTPURL(_ raw: String) -> Bool {
        M3UEPGAddressResolution.validHTTPURL(raw) != nil
    }

    /// Erkennt, ob `raw` (nach Trimmen, case-insensitiv) mit dem unverschlüsselten Schema
    /// `http://` beginnt — Grundlage für den Klartext-Hinweis im Quellenformular (B-767). Bewusst
    /// KEINE Gültigkeitsprüfung wie `isValidHTTPURL`: der Hinweis soll schon bei einer noch
    /// unvollständigen Eingabe erscheinen, sobald das Schema erkennbar unverschlüsselt ist —
    /// `"HTTP://provider"` oder `"  http://provider"` zählen genauso wie eine vollständige Adresse.
    public static func isPlainHTTPAddress(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
    }

    /// Pflichtfeld-Prüfung je `SourceKind` — identische Regel wie zuvor in
    /// `SourceEditView.isFormValid`. `.stalker` bleibt (wie im Bestand) grundsätzlich ungültig —
    /// der Typ ist in keinem Formular wählbar (Backlog).
    ///
    /// Die sechs flachen Parameter sind die im Task-5-Brief festgelegte, gemeinsame Schnittstelle
    /// für tvOS UND iOS/Task 6 (EINE Funktion für beide `SourceKind`-Zweige statt kind-spezifischer
    /// Overloads) — anders als bei `discoverArtworkTargets`/`NegotiationTuning` (Bündelung in einen
    /// Parameter-Struct) würde ein Struct hier die vorgegebene Aufrufform aufbrechen.
    public static func isFormValid( // swiftlint:disable:this function_parameter_count
        kind: SourceKind,
        displayName: String,
        playlistURL: String,
        serverURL: String,
        username: String,
        password: String,
        epgOverrideURL: String = ""
    ) -> Bool {
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .m3uURL:
            let override = epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return isValidHTTPURL(playlistURL) && (override.isEmpty || isValidHTTPURL(override))
        case .xtream:
            return isValidHTTPURL(serverURL)
                && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .stalker:
            return false
        }
    }

    /// Kodiert das Secret je Quelltyp — identische Regel wie zuvor in
    /// `SourceEditView.encodeSecret`: M3U → reine Playlist-Adresse als UTF-8-`Data` (v1) bzw.
    /// versionierter v2-JSON-Payload bei gesetzter Übersteuerung, Xtream → strukturierter
    /// JSON-Payload (`XtreamCredentialPayload`).
    ///
    /// B-733: Leser verstehen v1 und v2 (`ProviderAccess.m3uPayload`). Die Schreibregel selbst
    /// steht bei `M3UCredentialPayload.secretData` — neben dem Typ, den sie erzeugt, und damit
    /// von der Paketsuite aus pruefbar; diese Funktion reicht nur durch. Ohne Uebersteuerung
    /// entstehen v1-URL-Bytes, mit gueltiger Uebersteuerung v2-JSON.
    public static func encodeSecret(
        kind: SourceKind,
        playlistURL: String,
        serverURL: String,
        username: String,
        password: String,
        epgOverrideURL: String = ""
    ) -> Data? {
        switch kind {
        case .m3uURL:
            return M3UCredentialPayload.secretData(
                playlistURL: playlistURL, epgOverrideURL: epgOverrideURL
            )
        case .xtream:
            let trimmedServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: trimmedServer), let host = components.host else { return nil }
            let https = (components.scheme?.lowercased() == "https")
            let port = components.port ?? (https ? 443 : 80)
            let payload = XtreamCredentialPayload(
                host: host,
                port: port,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                // B-994: Ein mitkopiertes Leerzeichen ist im verdeckten Feld unsichtbar, und der
                // Anbieter lehnt die Anmeldung damit ab.
                password: password.trimmingCharacters(in: .whitespacesAndNewlines),
                https: https
            )
            return try? payload.encoded()
        case .stalker:
            return nil
        }
    }

    /// Ergebnis der Anlege-Auflösung (B-805): welcher Quelltyp und welches Secret tatsächlich
    /// gespeichert werden — nach stiller Xtream-Erkennung aus einer M3U-`get.php`-Adresse.
    public struct CreateResolution: Equatable, Sendable {
        public let kind: SourceKind
        public let secret: Data

        public init(kind: SourceKind, secret: Data) {
            self.kind = kind
            self.secret = secret
        }
    }

    /// **Nur fürs Anlegen** (Nutzerentscheid 2026-09-08, B-805): Aus einer M3U-Eingabe wird
    /// stillschweigend Xtream, wenn die Playlist-Adresse das Panel-Muster `…/get.php` mit
    /// `username` und `password` trägt und keine eigene EPG-Übersteuerung gesetzt ist. Sonst
    /// bleibt es M3U. Bestehende Quellen ändern ihren Typ nicht — dort weiter `encodeSecret`.
    ///
    /// Kein Netz-Ping: „möglich“ heißt Mustererkennung, nicht erfolgreiche API-Antwort.
    public static func resolveForCreate(
        kind: SourceKind,
        playlistURL: String,
        serverURL: String,
        username: String,
        password: String,
        epgOverrideURL: String = ""
    ) -> CreateResolution? {
        switch kind {
        case .m3uURL:
            let override = epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if override.isEmpty,
               let xtream = xtreamCredentials(fromPlaylistURL: playlistURL),
               let secret = try? xtream.encoded() {
                return CreateResolution(kind: .xtream, secret: secret)
            }
            guard let secret = encodeSecret(
                kind: .m3uURL, playlistURL: playlistURL, serverURL: serverURL,
                username: username, password: password, epgOverrideURL: epgOverrideURL
            ) else { return nil }
            return CreateResolution(kind: .m3uURL, secret: secret)
        case .xtream:
            guard let secret = encodeSecret(
                kind: .xtream, playlistURL: playlistURL, serverURL: serverURL,
                username: username, password: password, epgOverrideURL: epgOverrideURL
            ) else { return nil }
            return CreateResolution(kind: .xtream, secret: secret)
        case .stalker:
            return nil
        }
    }

    /// Liest Xtream-Zugangsdaten aus einer M3U-Playlist-Adresse, wenn sie dem Panel-Muster folgt.
    ///
    /// Bedingungen: gültige HTTP(S)-URL, letzte Pfadkomponente exakt `get.php`, Query enthält
    /// nicht-leere `username`- und `password`-Werte (Groß-/Kleinschreibung der Keys egal).
    /// Schema, Host und Port werden übernommen — Pfad-Präfixe vor `get.php` fallen weg, genau
    /// wie beim manuellen Xtream-Speichern (`encodeSecret` nutzt nur Host/Port).
    public static func xtreamCredentials(fromPlaylistURL raw: String) -> XtreamCredentialPayload? {
        guard let url = M3UEPGAddressResolution.validHTTPURL(raw) else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }

        let parts = components.percentEncodedPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.last == "get.php" else { return nil }

        let items = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let username = queryValue("username"), !username.isEmpty,
              let password = queryValue("password"), !password.isEmpty else { return nil }

        let https = components.scheme?.lowercased() == "https"
        let port = components.port ?? (https ? 443 : 80)
        return XtreamCredentialPayload(
            host: host, port: port, username: username, password: password, https: https
        )
    }

    /// Stille Xtream-Hebung eines bereits kodierten M3U-Secrets — für Kopplungs-Empfang und
    /// Drafts, die noch als `.m3u` ankommen. `nil`, wenn das Secret keine hebbaren
    /// `get.php`-Zugangsdaten trägt oder eine EPG-Übersteuerung enthält (die ginge sonst verloren).
    public static func promotedXtreamCreate(fromM3USecret secret: Data) -> CreateResolution? {
        guard let payload = try? ProviderAccess.m3uPayload(secret: secret) else { return nil }
        if let override = payload.epgOverrideURL,
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        guard let xtream = xtreamCredentials(fromPlaylistURL: payload.playlistURL),
              let encoded = try? xtream.encoded() else { return nil }
        return CreateResolution(kind: .xtream, secret: encoded)
    }

    /// Pairing-Send: stille Hebung nur, wenn der gehobene Typ in der Sitzung akzeptiert ist;
    /// sonst Fallback auf den angefragten Typ (z. B. TV nur-M3U → Empfang hebt später).
    public static func resolveForPairingSend(
        kind: SourceKind,
        playlistURL: String,
        serverURL: String,
        username: String,
        password: String,
        epgOverrideURL: String = "",
        acceptedKinds: Set<SourceKind>
    ) -> CreateResolution? {
        if let resolution = resolveForCreate(
            kind: kind, playlistURL: playlistURL, serverURL: serverURL,
            username: username, password: password, epgOverrideURL: epgOverrideURL
        ), acceptedKinds.contains(resolution.kind) {
            return resolution
        }
        guard acceptedKinds.contains(kind),
              let secret = encodeSecret(
                kind: kind, playlistURL: playlistURL, serverURL: serverURL,
                username: username, password: password, epgOverrideURL: epgOverrideURL
              ) else { return nil }
        return CreateResolution(kind: kind, secret: secret)
    }

    /// Plan für erneuten Submit einer noch nicht importierten Quelle (tvOS Formular/Draft).
    public enum ProvisionalResubmitPlan: Equatable, Sendable {
        case updateInPlace(secret: Data)
        case replaceAfterDelete(kind: SourceKind, secret: Data)
    }

    public static func provisionalResubmitPlan(
        existingKind: SourceKind,
        resolution: CreateResolution
    ) -> ProvisionalResubmitPlan {
        if existingKind == resolution.kind {
            return .updateInPlace(secret: resolution.secret)
        }
        return .replaceAfterDelete(kind: resolution.kind, secret: resolution.secret)
    }

    /// Löschung muss gelingen, bevor `create` läuft — sonst Doppelquelle (B-805).
    /// `@MainActor`: Aufrufer übergeben Closures mit UI-/SwiftData-Zustand; ohne Isolation
    /// meldet Complete Concurrency beim Release-Archive „sending non-Sendable closure“.
    @MainActor
    public static func createAfterSuccessfulDelete(
        delete: () async throws -> Void,
        create: () async throws -> Void
    ) async throws {
        try await delete()
        try await create()
    }
}

// `EPGMissingOnDeviceHint` lebt seit B-733 PR 5 (Punkt 6) in `IPTVSync/EPGOriginStatus.swift` —
// neben den übrigen Statustexten, die es ergänzt, statt hier bei der Formular-Validierung.

// `errorDescription(for:)` lebt seit B-765 bewusst NICHT hier, sondern weiter bei
// `Apple/Shared/SourceFormLogic+ErrorDescription.swift` (Erweiterung auf diesen Typ): sie braucht
// `ActivityQuiesceReasonText.string(for:)`, einen App-Layer-Text, der neben seinem SwiftUI-Pendant
// (`key(for:) -> LocalizedStringKey`, `ResetBlockedStartBanner.swift`) stehen muss (B-738-Begründung
// dort — zwei Formen desselben Literals dürfen nicht auseinanderlaufen). Ein Umzug hierher hätte
// entweder `ActivityQuiesceReasonText` gespalten oder `IPTVSync` eine SwiftUI-Abhängigkeit
// aufgezwungen — keins von beidem ist Teil dieses Vertrags (Import und Kopplungs-Empfang rufen
// `errorDescription` ohnehin nie auf, nur `isValidHTTPURL`/`isFormValid`/`encodeSecret`).
