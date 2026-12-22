import Foundation

/// Liest zuerst aus einem primären Store; wird dort nichts gefunden, wird zusätzlich ein
/// sekundärer Store versucht (Migrations-Fallback). Plattform-neutral und ohne `#if` — bewusst so,
/// damit die Fallback-LOGIK selbst (anders als die Store-WAHL in `SourceCredentialStore.live()`)
/// auf jedem Test-Target unit-testbar bleibt, auch wenn ein aufrufendes `#if os(tvOS)` im
/// jeweiligen Build gar nicht mitkompiliert wird.
///
/// Schreiben läuft NUR gegen den primären Store — `secondary` ist ausschließlich ein Lese-Fallback
/// für Bestandsdaten, die unter der anderen Policy liegen. Löschen räumt beide.
///
/// **Lesen schreibt nie** (B-947). Früher zog `load` einen Fund aus `secondary` in `primary` nach —
/// ohne das Lebenszyklus-Tor der Quelle (`SourceWriteGate.sourceLifecycle`). Zwei Rennen folgten
/// daraus: Ein gleichzeitiges Secret-Update des Trichters wurde mit dem alten Stand überschrieben, und
/// nach einem gleichzeitigen Löschen (auch dem App-Reset) tauchte das Secret einer gelöschten Quelle
/// gerätelokal wieder auf. Der Nachzug brachte nichts: Apple TV synchronisiert App-Schlüsselbund-Items
/// ohnehin nie über iCloud, der Bestand bleibt über den Fallback dauerhaft lesbar (Nutzerentscheid
/// 2026-12-14). `load` und `peek` lesen damit gleich; nur ihre Fehlerform unterscheidet sich.
public struct FallbackCredentialStore: CredentialStoring {
    private let primary: any CredentialStoring
    private let secondary: any CredentialStoring

    public init(primary: any CredentialStoring, secondary: any CredentialStoring) {
        self.primary = primary
        self.secondary = secondary
    }

    public func save(credentialRef: UUID, secret: Data) throws {
        try primary.save(credentialRef: credentialRef, secret: secret)
    }

    /// Erst primär; nur bei bestätigtem Fehlen (`notFound`) sekundär. Ein nicht lesbarer primärer
    /// Store wirft durch (B-746) — sonst überschattete ein sekundärer Treffer ein vorhandenes Item.
    public func load(credentialRef: UUID) throws -> Data {
        do {
            return try primary.load(credentialRef: credentialRef)
        } catch KeychainCredentialStoreError.notFound {
            return try secondary.load(credentialRef: credentialRef)
        }
    }

    public func delete(credentialRef: UUID) {
        primary.delete(credentialRef: credentialRef)
        secondary.delete(credentialRef: credentialRef)
    }

    /// Wie `load`: erst primär, bei bestätigtem Fehlen sekundär.
    public func peek(credentialRef: UUID) -> CredentialPeek {
        switch primary.peek(credentialRef: credentialRef) {
        case .absent: secondary.peek(credentialRef: credentialRef)
        case let other: other
        }
    }

    public func removeReporting(credentialRef: UUID) -> CredentialRemoval {
        let outcomes = [
            primary.removeReporting(credentialRef: credentialRef),
            secondary.removeReporting(credentialRef: credentialRef)
        ]
        if outcomes.contains(.failed) { return .failed }
        return outcomes.contains(.removed) ? .removed : .notFound
    }

    public func remove(credentialRef: UUID) -> Bool {
        let primaryGone = primary.remove(credentialRef: credentialRef)
        let secondaryGone = secondary.remove(credentialRef: credentialRef)
        return primaryGone && secondaryGone
    }
}

/// EINZIGE Quelle der Wahrheit für die plattform-bewusste Wahl des Quell-Credential-Stores
/// (Xtream-/M3U-Zugangsdaten einer `Source`). Jede Konstruktionsstelle im App-Code ruft `SourceCredentialStore.live()` statt direkt
/// `KeychainCredentialStore()` — so bleibt das Sync-Verhalten an GENAU einer Stelle entschieden.
///
/// - iOS/iPadOS: unverändert `synchronizable: true` (iCloud-Keychain-Sync bleibt, byte-identisches
///   Verhalten zu vorher).
/// - tvOS: Schreiben gerätelokal (`synchronizable: false`), Löschen räumt beide Varianten — Apple synchronisiert
///   App-Keychain-Items auf Apple TV grundsätzlich nie über iCloud (Plattformgrenze). Lesen
///   versucht zuerst gerätelokal, bei bestätigtem Fehlen zusätzlich synchronisierbar (Fallback für
///   Bestands-Secrets, die vor diesem Fix auf einem Apple TV angelegt wurden); gelesen wird ohne
///   Nachzug (B-947).
public enum SourceCredentialStore {
    public static func live() -> any CredentialStoring {
#if os(tvOS)
        FallbackCredentialStore(
            primary: KeychainCredentialStore(synchronizable: false),
            secondary: KeychainCredentialStore(synchronizable: true)
        )
#else
        KeychainCredentialStore(synchronizable: true)
#endif
    }
}
