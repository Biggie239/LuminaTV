import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

extension VendedCredentialKind {
    /// Der TMDB-Schlüssel für 2.0 (B-902): gerätelokaler Platz `TMDBKeyConfiguration.vendedKeyRef`,
    /// Abdruck und Ablage über `TMDBKeyConfiguration`, Dienstweg `/v1`.
    ///
    /// **Der Abdruck eines abgelehnten Schlüssels geht nicht an den Dienst** — `/v1` kennt das Feld
    /// nicht; die Signaturen tragen ihn deshalb gar nicht erst. Der Vendor merkt ihn sich trotzdem: Liefert der Dienst denselben Schlüssel wieder,
    /// legt er ihn nicht ab und wartet mit Wiederholungspause (Plan 7.2). Ein Tausch des Secrets im
    /// Dienst erreicht die Geräte beim nächsten Versuch.
    ///
    /// - Parameter log: Im Betrieb der Logger der TMDB-Kategorie; ein Test reicht einen Mitschnitt.
    static func tmdb(
        transport: any KeyVendorTransporting,
        store: any CredentialStoring,
        log: VendingLog = VendingLog(logger: KeyVendingLog.tmdbLogger)
    ) -> VendedCredentialKind {
        VendedCredentialKind(
            stateKeys: .tmdb,
            log: log,
            stored: { TMDBKeyConfiguration.vendedKey(store: store) },
            save: { try TMDBKeyConfiguration.saveVendedKey($0, store: store) },
            discard: { TMDBKeyConfiguration.removeVendedKey(store: store) },
            fingerprint: { TMDBKeyConfiguration.fingerprint(of: $0) },
            challenge: { try await transport.challenge() },
            attest: { keyID, challenge, attestation in
                let vended = try await transport.attest(keyID: keyID, challenge: challenge, attestation: attestation)
                return VendedSecret(value: vended.apiKey, expiresIn: vended.expiresIn)
            },
            requestWithAssertion: { keyID, challenge, assertion in
                let vended = try await transport.requestKey(keyID: keyID, challenge: challenge, assertion: assertion)
                return VendedSecret(value: vended.apiKey, expiresIn: vended.expiresIn)
            },
            noteHaltChange: { TMDBKeyConfiguration.bumpNoticeGeneration(defaults: $0) }
        )
    }
}

extension MetadataKeyVendor {
    /// Der Vendor für den TMDB-Schlüssel (`/v1`, B-902). **Der einzige Abholweg in 2.0
    /// (Invariante I4):** Der TheTVDB-Weg (`/v2`) entfiel im selben PR, damit nie zwei Wege
    /// dieselbe Attest-Kennung benutzen — der Dienst verlangt, dass der Zähler jeder Assertion
    /// steigt, und zwei sich überholende Wege ließen ihn das Gerät als `untrusted` einstufen.
    ///
    /// Einen Schlüssel des Nutzers gibt es nicht (F3).
    public init(
        keyTransport: any KeyVendorTransporting,
        attestation: any AttestationProviding,
        store: any CredentialStoring,
        defaults: DefaultsBox = DefaultsBox(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            kind: .tmdb(transport: keyTransport, store: store),
            attestation: attestation,
            defaults: defaults,
            now: now,
            // Während eines Resets startet und schreibt der Abholweg nichts, und eine
            // Antwort von vor dem Reset trägt auch nach der Freigabe nichts mehr nach.
            isAllowed: { ActivityQuiesce.shared.mayStart() },
            resetEpoch: { ActivityQuiesce.shared.epoch },
            guardedWrite: { epoch, body in try ActivityQuiesce.shared.performGuardedWrite(sinceEpoch: epoch, body) }
        )
    }
}
