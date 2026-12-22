import Foundation
import Security
import Testing
import IPTVProviders
@testable import IPTVSync

/// **Welcher Keychain-Fehlschlag vergeht und welcher bleibt** (B-746).
///
/// **Warum diese Unterscheidung eine eigene Prüfung verdient.** Sie entscheidet, ob ein Download
/// später von allein wieder anläuft oder sichtbar scheitert — und beide Antworten sind auf ihre
/// Weise gefährlich. Die erste Fassung dieses PRs klassifizierte **negativ**: alles außer „Item
/// nicht gefunden" galt als vorübergehend. Damit wären auch dauerhafte Zustände — ein beschädigtes
/// Item, eine fehlende Berechtigung — still in eine Endlos-Wiederholung gewandert, ohne der
/// Nutzerin je einen Fehler zu zeigen. Umgekehrt macht eine zu enge Liste den eigentlichen Fix
/// wirkungslos.
///
/// **Die Liste ist deshalb positiv und klein**, und jeder Eintrag muss von selbst vergehen können.
///
/// **Diese Tests brauchen keine echte Keychain** — die Einordnung ist eine reine Funktion. Das ist
/// Absicht: Die vier Tests, die eine echte Keychain brauchten, liegen seit B-705 app-gehostet,
/// weil sie im Paketbündel mit -34018 scheiterten und dadurch in **jedem** Lauf übersprungen
/// wurden.
@Suite struct KeychainReadClassificationTests {

    @Test func aLockedDeviceIsTemporary() {
        // Der gemessene Anlass von B-746: gesperrtes Gerät, geschützte Daten nicht entschlüsselbar.
        #expect(KeychainReadClassification.isTemporary(errSecInteractionNotAllowed))
        #expect(
            KeychainReadClassification.failure(for: errSecInteractionNotAllowed)
                == .unavailable(errSecInteractionNotAllowed)
        )
    }

    @Test func anUnavailableKeychainIsPermanentUntilProvenOtherwise() {
        // **Dieser Status stand kurzzeitig auf der Positivliste — mit der Begründung „derselbe
        // Grund, nur früher im Ablauf". Das war eine Annahme, kein Beleg.** Apples Header sagt
        // „kein Schlüsselbund verfügbar; ein Neustart kann nötig sein", und ein Neustart klingt
        // nicht von selbst ab. Er gilt deshalb als dauerhaft und scheitert sichtbar, bis ein
        // Gerätebefund das Gegenteil zeigt — der protokollierte Status macht genau das möglich.
        #expect(KeychainReadClassification.isTemporary(errSecNotAvailable) == false)
        #expect(
            KeychainReadClassification.failure(for: errSecNotAvailable)
                == .readFailed(errSecNotAvailable)
        )
    }

    @Test func aMissingEntitlementIsPermanent() {
        // **Der Fall, an dem die erste Fassung gescheitert wäre.** Eine fehlende Berechtigung
        // vergeht nicht durch Entsperren; sie wiederholt zu versuchen hieße, die Nutzerin vor einer
        // ewig wartenden Zeile stehen zu lassen, ohne ihr den echten Defekt zu zeigen.
        #expect(KeychainReadClassification.isTemporary(errSecMissingEntitlement) == false)
        #expect(
            KeychainReadClassification.failure(for: errSecMissingEntitlement)
                == .readFailed(errSecMissingEntitlement)
        )
    }

    @Test func aDecodeFailureIsPermanent() {
        // Ein beschädigtes Item bleibt beschädigt. Ein zweiter Versuch fände dieselben Bytes vor.
        #expect(KeychainReadClassification.isTemporary(errSecDecode) == false)
        #expect(
            KeychainReadClassification.failure(for: errSecDecode) == .readFailed(errSecDecode)
        )
    }

    @Test func aMissingItemStaysItsOwnAnswer() {
        // `errSecItemNotFound` ist die einzige **Auskunft über das Item** und bleibt von der
        // ganzen Unterscheidung unberührt — sonst verlöre die Kette ihren endgültigen Fall.
        #expect(KeychainReadClassification.failure(for: errSecItemNotFound) == .notFound)
    }
}

/// Ein Store, der auf jedes Lesen mit einem festen Fehler antwortet.
private struct FailingCredentialStore: CredentialStoring, Sendable {
    let error: KeychainCredentialStoreError
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data { throw error }
    func delete(credentialRef: UUID) {}
}

/// **Die Einordnung muss bis zum Anbieterzugang durchkommen** (B-746).
///
/// Ohne diese Prüfung bliebe die saubere Klassifikation eine Insel: `ProviderAccess` fängt den
/// Lesefehler ab, und wenn es dort wieder alles in einen Topf würfe, wäre nichts gewonnen. Die
/// beiden Fälle müssen sich hier noch unterscheiden — erst danach übersetzt der Resolver sie in
/// die zwei Wege, die eine Downloadzeile nehmen kann.
@Suite struct ProviderAccessCredentialFailureTests {

    private func quelle() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Testquelle",
            credentialRef: UUID(), createdAt: .now
        )
    }

    @Test func aTemporaryReadFailureStaysDistinguishable() throws {
        let store = FailingCredentialStore(error: .unavailable(errSecInteractionNotAllowed))
        #expect(throws: XtreamAccessError.credentialUnavailable(errSecInteractionNotAllowed)) {
            try ProviderAccess.xtreamClient(
                source: quelle(), store: store, transport: HTTPTransport { _ in Data() }
            )
        }
    }

    @Test func anUnavailableKeychainAlsoTakesTheVisibleFailurePath() throws {
        // Die Ende-zu-Ende-Absicherung zum Test oben: Der Status bleibt nicht irgendwo als
        // „dauerhaft" liegen, sondern nimmt wirklich den sichtbaren Weg — keine wartende Zeile,
        // kein wiederkehrender Wecker.
        let store = FailingCredentialStore(error: .readFailed(errSecNotAvailable))
        #expect(throws: XtreamAccessError.missingCredential) {
            try ProviderAccess.xtreamClient(
                source: quelle(), store: store, transport: HTTPTransport { _ in Data() }
            )
        }
    }

    @Test func aPermanentReadFailureIsTreatedAsAMissingCredential() throws {
        // **Dauerhaft heißt: sichtbar scheitern.** `missingCredential` ist der bestehende
        // endgültige Weg — die Zeile landet darüber in `.failed` mit `sourceUnavailable`, statt
        // still in der Warteschlange zu verharren. Bewusst KEIN dritter Weg nach oben: Für die
        // Nutzerin ist „unlesbar" und „nicht da" dieselbe Handlung — Zugangsdaten prüfen.
        let store = FailingCredentialStore(error: .readFailed(errSecDecode))
        #expect(throws: XtreamAccessError.missingCredential) {
            try ProviderAccess.xtreamClient(
                source: quelle(), store: store, transport: HTTPTransport { _ in Data() }
            )
        }
    }
}
