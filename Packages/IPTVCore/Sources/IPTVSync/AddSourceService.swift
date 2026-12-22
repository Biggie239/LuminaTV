import Foundation
import IPTVModels

public enum AddSourceServiceError: Error, Sendable, Equatable {
    /// Der Anzeigename ist leer oder besteht nur aus Whitespace.
    case emptyDisplayName
}

/// Orchestriert das Anlegen einer `Source`: legt bei vorhandenem Secret zuerst einen
/// `credentialRef` in der `CredentialStoring`-Ablage an, dann die `Source` selbst im
/// `SourceRepository`. Das Secret verlässt diesen Typ nie in Richtung SwiftData.
public struct AddSourceService: Sendable {
    private let repository: any SourceCreating
    private let store: any CredentialStoring

    public init(repository: any SourceCreating, store: any CredentialStoring) {
        self.repository = repository
        self.store = store
    }

    /// Legt eine neue Quelle an. Bei `secret != nil` wird zuerst ein frischer `credentialRef`
    /// erzeugt und das Secret darunter im `CredentialStoring` abgelegt — erst danach entsteht
    /// die `Source` mit diesem Verweis. Bei `secret == nil` bleibt `credentialRef` leer
    /// (z. B. für Quelltypen ohne Zugangsdaten).
    /// - Returns: Die `id` der angelegten (oder deduplizierten) `Source`.
    @discardableResult
    public func addSource(kind: SourceKind, displayName: String, secret: Data?) async throws -> UUID {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw AddSourceServiceError.emptyDisplayName }

        var credentialRef: UUID?
        if let secret, !secret.isEmpty {
            let ref = UUID()
            try store.save(credentialRef: ref, secret: secret)
            credentialRef = ref
        }

        do {
            return try await repository.add(
                kind: kind, displayName: trimmedName, credentialRef: credentialRef
            )
        } catch {
            // Rollback: schlägt das Anlegen der Source fehl, das gerade geschriebene Secret wieder
            // entfernen — sonst bliebe ein verwaistes Credential in der (synchronisierten) Keychain.
            if let credentialRef {
                store.delete(credentialRef: credentialRef)
            }
            throw error
        }
    }

    /// Überschreibt das Secret unter einer BESTEHENDEN `credentialRef` — es entsteht keine neue Ref.
    /// Dünner Durchstich auf `CredentialStoring.save`, das per In-Place-Update (`SecItemUpdate`)
    /// überschreibt, ohne das alte Secret zwischenzeitlich zu löschen (siehe
    /// `KeychainCredentialStore.save`). Fürs Bearbeiten-Formular (Task 6): der
    /// Anzeigename/Quelltyp bleibt unverändert, nur das Secret wechselt.
    ///
    /// Aufrufer-Disziplin: `CredentialStoring.save` prüft NICHT, ob
    /// unter `credentialRef` bereits ein Eintrag existiert — ein unbekannter/frischer `ref` wirft
    /// deshalb keinen Fehler, sondern legt still ein neues Secret an. Nur mit einer `credentialRef`
    /// aufrufen, die nachweislich zu einer bestehenden `Source` gehört (z.B. `snapshot.credentialRef`
    /// aus einem geladenen `SourceSnapshot`, wie in `SourceEditView.saveEditedSource`).
    public func updateSecret(credentialRef: UUID, secret: Data) throws {
        try store.save(credentialRef: credentialRef, secret: secret)
    }

    /// Lädt das Secret zu einer `credentialRef` fürs Formular-Prefill. Wirft `.notFound`, wenn die
    /// Ref unbekannt ist (z. B. verwaiste Referenz).
    public func loadSecret(credentialRef: UUID) throws -> Data {
        try store.load(credentialRef: credentialRef)
    }
}
