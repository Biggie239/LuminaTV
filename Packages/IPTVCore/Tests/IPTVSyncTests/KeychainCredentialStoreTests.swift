import Foundation
import Testing
@testable import IPTVSync

// **B-705: Hier stehen nur noch die Tests, die OHNE echte Keychain auskommen.** Die vier, die eine
// brauchten, sind nach `Apple/Tests/KeychainCredentialStoreHostedTests.swift` gezogen — im
// Paket-Testbündel scheiterte dort jeder Zugriff mit -34018 („eine erforderliche Berechtigung
// fehlt"), sie wurden also in JEDEM Lauf übersprungen statt ausgeführt.
//
// Die folgenden drei prüfen die plattform-neutrale Fallback-LOGIK von `FallbackCredentialStore`
// (hinter der tvOS-Auswahl in `SourceCredentialStore.live()`) bewusst über zwei
// `InMemoryCredentialStore`-Instanzen statt der echten Keychain: so laufen sie in JEDER Umgebung.
// `InMemoryCredentialStore.load` wirft bei fehlendem Eintrag exakt `KeychainCredentialStoreError.
// notFound` — denselben Fall, den `FallbackCredentialStore.load` abfängt. Der reale, beidseitige
// `kSecAttrSynchronizable`-Filter an der echten Keychain steht in der gehosteten Datei.

/// Sekundärer Store, der zwischen „primär fehlt" und der Rückgabe seines Funds eine fremde Mutation
/// einschiebt — die Lücke, in der früher der Nachzug lief. Deterministisch statt eines echten Rennens.
private final class InterleavingSecondary: CredentialStoring, @unchecked Sendable {
    let inner: InMemoryCredentialStore
    private let lock = NSLock()
    private var interleave: (@Sendable () -> Void)?
    init(inner: InMemoryCredentialStore = InMemoryCredentialStore(), interleave: @escaping @Sendable () -> Void) {
        self.inner = inner
        self.interleave = interleave
    }
    func save(credentialRef: UUID, secret: Data) throws { try inner.save(credentialRef: credentialRef, secret: secret) }
    func load(credentialRef: UUID) throws -> Data {
        let found = try inner.load(credentialRef: credentialRef)
        let step = lock.withLock { () -> (@Sendable () -> Void)? in defer { interleave = nil }; return interleave }
        step?()
        return found
    }
    func delete(credentialRef: UUID) { inner.delete(credentialRef: credentialRef) }
}

/// Ein Store, der auf jedes Lesen mit „nicht verfügbar" antwortet — der gesperrte Schlüsselbund
/// als Test-Double (B-746). Bewusst kein Schalter am gemeinsamen `InMemoryCredentialStore`: Der
/// beantwortet die Frage „ist ein Secret da?", und ein zweiter Modus darin lüde dazu ein, beide
/// Fragen zu vermischen.
private struct UnavailableCredentialStore: CredentialStoring, Sendable {
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data {
        throw KeychainCredentialStoreError.unavailable(errSecInteractionNotAllowed)
    }
    func delete(credentialRef: UUID) {}
}

/// Fallback-Logik von `FallbackCredentialStore` (B-746, B-947) — als Suite, damit `TEST_ONLY` sie gezielt
/// ansteuern kann.
@Suite struct FallbackCredentialStoreTests {

    /// `primary` (gerätelokal) leer, Secret nur in `secondary` (synchronisierbar) — simuliert ein vor
    /// dem Fix auf einem Apple TV über iCloud-Keychain-Sync angelegtes Bestands-Secret. `load` findet
    /// es über den Fallback, schreibt aber nichts nach `primary` (B-947: Lesen schreibt nie).
    @Test
    func fallbackCredentialStoreFindetSecretNurUeberSekundaerenStoreOhneNachzug() throws {
        let local = InMemoryCredentialStore()
        let synced = InMemoryCredentialStore()
        let fallback = FallbackCredentialStore(primary: local, secondary: synced)
        let ref = UUID()
        let secret = Data("bestehendes-sync-passwort".utf8)
        try synced.save(credentialRef: ref, secret: secret)

        #expect(try fallback.load(credentialRef: ref) == secret)
        #expect(try fallback.load(credentialRef: ref) == secret, "bleibt über den Fallback lesbar")
        #expect(local.value(for: ref) == nil, "kein Nachzug in den gerätelokalen Store")
        #expect(synced.value(for: ref) == secret)
    }

    /// B-947, Weg 1: Ein Secret-Update des Trichters (schreibt nur `primary`) landet, während `load` den alten
    /// Stand aus `secondary` liest. Danach muss `primary` den neuen Stand halten, und `load` liefert ihn.
    @Test
    func einGleichzeitigesUpdateWirdVomLesenNichtUeberschrieben() throws {
        let local = InMemoryCredentialStore()
        let ref = UUID()
        let fresh = Data("neues-passwort".utf8)
        let synced = InterleavingSecondary { try? local.save(credentialRef: ref, secret: fresh) }
        try synced.inner.save(credentialRef: ref, secret: Data("altes-passwort".utf8))
        let fallback = FallbackCredentialStore(primary: local, secondary: synced)

        _ = try fallback.load(credentialRef: ref)

        #expect(local.value(for: ref) == fresh)
        #expect(try fallback.load(credentialRef: ref) == fresh)
    }

    /// B-947, Weg 2: Die Quelle (oder per App-Reset alles) wird gelöscht, während `load` liest. Das Secret
    /// darf danach in keinem der beiden Stores wieder auftauchen.
    @Test
    func einGleichzeitigesLoeschenHinterlaesstKeinSecret() throws {
        let local = InMemoryCredentialStore()
        let syncedInner = InMemoryCredentialStore()
        let ref = UUID()
        // Das Löschen räumt beide Speicher direkt; dass `FallbackCredentialStore.delete` an beide
        // weiterreicht, belegt `fallbackCredentialStoreDeleteRaeumtPrimaryUndSecondary`.
        let synced = InterleavingSecondary(inner: syncedInner) {
            local.delete(credentialRef: ref)
            syncedInner.delete(credentialRef: ref)
        }
        try syncedInner.save(credentialRef: ref, secret: Data("geloeschte-quelle".utf8))
        let fallback = FallbackCredentialStore(primary: local, secondary: synced)

        _ = try fallback.load(credentialRef: ref)

        #expect(local.value(for: ref) == nil)
        #expect(syncedInner.value(for: ref) == nil)
        #expect(fallback.peek(credentialRef: ref) == .absent)
    }

    /// Gegenprobe: `save` schreibt NUR gegen `primary` (gerätelokal) — `secondary` bleibt unangetastet.
    @Test
    func fallbackCredentialStoreSchreibtNurGegenPrimary() throws {
        let local = InMemoryCredentialStore()
        let synced = InMemoryCredentialStore()
        let fallback = FallbackCredentialStore(primary: local, secondary: synced)
        let ref = UUID()
        let secret = Data("frisch-lokales-passwort".utf8)

        try fallback.save(credentialRef: ref, secret: secret)

        #expect(local.value(for: ref) == secret)
        #expect(synced.value(for: ref) == nil) // secondary ist reiner Lese-Fallback, kein Schreibziel.
        #expect(try fallback.load(credentialRef: ref) == secret)
    }

    /// `delete` räumt BEIDE Varianten — ein Secret, das (aus welchem Grund auch immer) unter beiden
    /// Policies liegt, muss nach `delete` komplett weg sein, nicht nur unter `primary`.
    @Test
    func fallbackCredentialStoreDeleteRaeumtPrimaryUndSecondary() throws {
        let local = InMemoryCredentialStore()
        let synced = InMemoryCredentialStore()
        let fallback = FallbackCredentialStore(primary: local, secondary: synced)
        let ref = UUID()

        try local.save(credentialRef: ref, secret: Data("lokal".utf8))
        try synced.save(credentialRef: ref, secret: Data("sync".utf8))

        fallback.delete(credentialRef: ref)

        #expect(local.value(for: ref) == nil)
        #expect(synced.value(for: ref) == nil)
    }

    /// **Ein nicht lesbarer primärer Store darf den Fallback NICHT auslösen** (B-746).
    ///
    /// Der Fallback beantwortet genau eine Frage: „Liegt dieses Secret noch unter der alten Policy?"
    /// Er setzt voraus, dass der primäre Store geantwortet hat — und `notFound` ist eine Antwort.
    /// Schweigt er dagegen, weil das Gerät gesperrt ist, wäre ein Treffer im sekundären Store ein
    /// Fehlschluss: Er überschattete ein vorhandenes primäres Item. Der neue Fehlerfall muss deshalb
    /// durchpropagieren.
    @Test
    func einNichtLesbarerPrimaerstoreUeberspringtDenFallbackNicht() throws {
        let synced = InMemoryCredentialStore()
        let fallback = FallbackCredentialStore(primary: UnavailableCredentialStore(), secondary: synced)
        let ref = UUID()
        try synced.save(credentialRef: ref, secret: Data("waere-da-aber-zaehlt-nicht".utf8))

        #expect(throws: KeychainCredentialStoreError.self) {
            try fallback.load(credentialRef: ref)
        }
    }
}
