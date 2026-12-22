import Foundation
import Observation

/// Ergebnis einer PIN-Prüfung (B-876).
public enum ParentalVerifyOutcome: Sendable, Equatable {
    case verified
    /// Falsche PIN. `wait` ist gesetzt, sobald nach diesem Fehlversuch gewartet werden muss.
    case wrong(remainingFreeAttempts: Int, wait: TimeInterval?)
    /// Es läuft eine Wartezeit; es wurde nichts geprüft.
    case waiting(TimeInterval)
    /// Es gibt keine PIN.
    case noPIN
    /// Der Speicher antwortet nicht eindeutig oder lässt sich nicht beschreiben (fail-closed).
    case storeUnreadable
    /// Eine andere Prüfung läuft noch, oder der Jugendschutz ist in diesem Build nicht angeboten.
    case notAvailable
}

/// Ergebnis des Festlegens einer PIN (Einrichten und „Neue PIN festlegen").
public enum ParentalSetupOutcome: Sendable, Equatable {
    case saved
    /// Die zweite Eingabe weicht von der ersten ab.
    case mismatch
    /// Auf dem Gerät ist kein Gerätecode gesetzt.
    case passcodeRequired
    /// Der Weg ist nicht freigegeben (es gibt schon eine PIN, oder die Geräteprüfung fehlt).
    case notAllowed
    case storeFailure
    /// Nur beim Einrichten (B-922): Die Sperrliste ist unlesbar oder stammt von einem neueren Build.
    /// Sie wird nie überschrieben, und ohne sie gehen die beiden Sperren nicht an — also wird auch
    /// keine PIN gespeichert.
    case lockListUnavailable
}

/// Wofür eine neue PIN festgelegt wird. Jeder Zweck verlangt seine eigene, kurzlebige Freigabe.
public enum ParentalNewPINPurpose: Sendable, Equatable {
    /// Erste PIN (Sitzung ohne PIN).
    case setUp
    /// Ändern: braucht die Freigabe der erfolgreich geprüften alten PIN (`verify(_:grantsChange:)`).
    case change
    /// „PIN vergessen?": braucht die Freigabe der Geräteprüfung.
    case replace
}

/// Ergebnis von `beginNewPIN`: Die erste Eingabe ist als Kandidat gemerkt (nur als Prüfwert).
public enum ParentalCandidateOutcome: Sendable, Equatable {
    case ready
    case passcodeRequired
    /// Keine gültige Freigabe, oder sie wurde inzwischen widerrufen (Hintergrund, Abbruch).
    case notAllowed
}

/// Stand des Tors eines sensiblen Bereichs (`ParentalControlModel.gate(for:)`, B-906 PR A).
public enum ParentalSettingsGate: Sendable, Equatable {
    /// Nichts zu tun: kein Jugendschutz, keine PIN, Sitzung offen oder Sperre für den Bereich aus.
    case open
    /// Der Speicher wird noch gelesen.
    case loading
    /// PIN nötig.
    case locked
    /// Der Speicher war nicht lesbar: Zugang gesperrt, „Erneut versuchen" bleibt.
    case unavailable
}

/// Antwort des Modells an die Zielansichten (B-876, Schicht A).
public enum ParentalContentGate: Sendable, Hashable {
    /// Nichts zu tun: kein Jugendschutz, keine PIN, Sitzung offen oder nichts gesperrt.
    case open
    /// Das Modell liest noch: nichts öffnet sich.
    case loading
    /// Gesperrt, und es greift eine Liste: die Ziel-Kategorie muss geprüft werden
    /// (`ContentLockResolver`).
    case lookup
    /// Alles gilt als gesperrt (Speicher oder Liste unlesbar).
    case blocked
}

/// Zustand der Sperrliste für die Oberfläche.
public enum ParentalLockListHealth: Sendable, Equatable {
    case ok
    /// Von einem neueren Build geschrieben — nicht bearbeitbar, nie überschreiben.
    case unknownVersion
    case unreadable
}

/// Das **kleine** Modell der Jugendschutz-Flächen auf iPhone und iPad (B-876 PR 4): Sitzung, Zugriff
/// auf den Speicher und die Fehlversuchs-Wartezeiten. Das App-weite Modell mit Hintergrund-Sperre
/// und Momentaufnahme für Listen folgt in PR 6 und baut auf diesem auf.
///
/// - **Nichts ohne Schalter:** Ist `isOffered` falsch, lädt es nichts, liefert `.open` und lässt
///   keine Änderung zu.
/// - **Blockierendes abseits des Hauptakteurs:** Schlüsselbund-Zugriffe und die PBKDF2-Ableitung
///   laufen in `@concurrent`-Funktionen.
/// - **Fail-closed:** Ein unlesbarer PIN-Datensatz gilt als „PIN gesetzt" (`.unavailable`), eine
///   unlesbare Liste als „Einstellungen gesperrt".
/// - **Keine PIN im Zustand.** Die PIN läuft als `ParentalPIN` (nicht ausgebbar) durch einen
///   Aufruf. Zwischen zwei Eingaben hält das Modell nur einen gesalzenen Prüfwert (Kandidat) und
///   eine Freigabe.
/// - **Generation gegen verspätete Antworten.** Hintergrund und Abbruch erhöhen `generation`.
///   Jede asynchrone Operation merkt sich ihren Stand und wendet ihr Ergebnis nur an, wenn er
///   unverändert ist; Freigaben und Kandidaten sind an eine Generation gebunden und erlöschen mit
///   ihr. Ein spätes `.verified` kann die Hintergrundsperre deshalb nie aufheben.
@MainActor
@Observable
public final class ParentalControlModel {
    public let isOffered: Bool
    public private(set) var isLoaded = false
    public private(set) var session: ParentalSession = .noPIN
    /// Die gespeicherte Liste, oder die Voreinstellung (beide Schalter an), wenn keine existiert.
    public internal(set) var lockList: ContentLockList = ParentalControlModel.fallbackList
    public private(set) var lockListHealth: ParentalLockListHealth = .ok
    /// Ende der laufenden Wartezeit nach Fehlversuchen; `nil` = keine.
    public private(set) var waitUntil: Date?
    /// Steigt bei jeder Änderung, die Aufrufer beobachten sollen (Muster `*Revision`).
    public private(set) var revision = 0
    /// Zähler der Katalog-Änderungen (Import, Aktualisierung); Näheres an `lockEpoch`.
    public internal(set) var catalogEpoch = 0
    /// Letztes Scheitern eines Sperrens aus dem Kontextmenü (B-876 PR 8), bis die Oberfläche es
    /// quittiert hat. `nil` im Normalfall.
    public internal(set) var lockWriteFailure: ParentalLockWriteFailure?

    /// Der Sperrstand für Verbraucher außerhalb des Hauptakteurs (Zappen). Das Modell ist der
    /// einzige Schreiber; `publishChange()` hält ihn mit `revision` im Gleichschritt.
    @ObservationIgnored public nonisolated let snapshotBox = ContentLockSnapshotBox(.off)

    let store: any ParentalControlStoring
    private let authenticator: any DeviceOwnerAuthenticating
    private let now: @Sendable () -> Date
    var isBusy = false
    /// Steigt bei Hintergrund und Abbruch; widerruft damit jede laufende Operation und Freigabe.
    private var generation = 0
    /// Generation, in der die alte PIN erfolgreich geprüft wurde (nur für `.change`).
    private var changeAuthorizedGeneration: Int?
    /// Generation, in der die Geräteprüfung erfolgreich war (nur für `.replace`).
    private var deviceOwnerAuthorizedGeneration: Int?
    private var candidate: Candidate?
    /// Ob die Sperrliste im Speicher tatsächlich steht (`false`: `lockList` ist nur die Voreinstellung).
    var lockListIsStored = false

    /// Jeder Weg, der in den Speicher schreibt, läuft hier durch (B-922; siehe `load()`).
    @ObservationIgnored private let storeWrites = ParentalStoreWriteTracker()

    /// Die erste Eingabe einer neuen PIN — nur als gesalzener Prüfwert, nie als Ziffern.
    private struct Candidate {
        let record: PINRecord
        let purpose: ParentalNewPINPurpose
        let generation: Int
    }

    // `ContentLockList()` ist nur dann `nil`, wenn der Deckel verletzt wäre — mit leeren Mengen nie.
    private static let fallbackList: ContentLockList = ContentLockList()!

    public init(
        store: any ParentalControlStoring,
        authenticator: any DeviceOwnerAuthenticating,
        isOffered: Bool,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.authenticator = authenticator
        self.isOffered = isOffered
        self.now = now
        snapshotBox.store(lockSnapshot)
    }

    /// Jede Änderung von Sitzung, Liste oder Ladezustand läuft hier durch: `revision` steigt, und
    /// der Sperrstand für andere Akteure wird nachgezogen.
    func publishChange() {
        revision += 1
        snapshotBox.store(lockSnapshot)
    }

    // MARK: - Abgeleitete Zustände

    public var hasPIN: Bool { session != .noPIN }

    /// Steigt bei jedem Wieder-Sperren und Abbruch (B-906): Meldungen, die den Zustand der
    /// Sperrliste verraten, gelten nur in der Sitzung, aus der sie stammen.
    public var sessionEpoch: Int { generation }

    /// Für Tests und die Oberfläche: Hält das Modell gerade einen Kandidaten oder eine Freigabe?
    public var hasPendingCandidate: Bool { candidate != nil }
    public var hasChangeAuthorization: Bool { isAuthorized(.change) }
    public var hasDeviceOwnerAuthorization: Bool { isAuthorized(.replace) }

    /// Der Sperrstand als unveränderlicher Wert für Repositories und Ansichten. **Fail-closed:**
    /// Ein unlesbarer Speicher oder eine unlesbare Liste im gesperrten Zustand ergibt „alles
    /// gesperrt"; ein noch nicht geladenes Modell ebenfalls (nichts öffnet sich, bevor bekannt ist,
    /// was gilt). Ohne Build-Schalter ist der Stand immer `.off`.
    public var lockSnapshot: ContentLockSnapshot {
        guard isOffered else { return .off }
        guard isLoaded else { return .lockEverything }
        switch session {
        case .noPIN: return .off
        case .unlocked: return .unlocked
        case .unavailable: return .lockEverything
        case .locked: return lockListHealth == .ok ? .enforced(lockList) : .lockEverything
        }
    }

    /// Die Sitzung ist offen (PIN eingegeben, noch nicht im Hintergrund gewesen). Nur dann gibt es
    /// etwas, das der App-Umschalter nicht zeigen darf.
    public var isSessionOpen: Bool { isOffered && isLoaded && session == .unlocked }

    /// Was die Zielansichten (Detailseiten, Player, Gruppenansichten) tun müssen.
    public var contentGate: ParentalContentGate {
        guard isOffered else { return .open }
        guard isLoaded else { return .loading }
        switch lockSnapshot {
        case .off, .unlocked: return .open
        case .lockEverything: return .blocked
        case .enforced(let list): return list.canLockAnything ? .lookup : .open
        }
    }

    /// Ob die Sperrliste bearbeitet werden darf: nur in offener Sitzung (oder ohne PIN) und bei
    /// lesbarer Liste.
    public var canEditLockList: Bool {
        isOffered && isLoaded && lockListHealth == .ok && (session == .unlocked || session == .noPIN)
    }

    /// Ob auf dem Gerät ein Gerätecode gesetzt ist — Voraussetzung jeder PIN-Einrichtung.
    public func devicePasscodeIsSet() async -> Bool {
        await authenticator.isDevicePasscodeSet()
    }

    // MARK: - Laden

    /// Liest PIN, Zähler und Liste. Idempotent; eine offene Sitzung bleibt offen, solange der
    /// Datensatz lesbar ist („Erneut versuchen" nach einem Lesefehler).
    ///
    /// **Nie ein überholtes Ergebnis** (B-922): Hat das Modell während des Lesens
    /// geschrieben (`storeWrites`), wird verworfen und nach dem Schreiben neu gelesen, höchstens
    /// `maxLoadRounds`-mal. Danach gilt der Stand des Schreibers, der selbst veröffentlicht; ein nie
    /// geladenes Modell bleibt fail-closed ungeladen bis zum nächsten `load()`.
    public func load() async {
        guard isOffered else { return }
        for _ in 0..<Self.maxLoadRounds {
            await storeWrites.waitUntilIdle()
            // Abgebrochen: weder lesen noch veröffentlichen.
            guard !Task.isCancelled else { return }
            // Je Runde genau ein Paar aus Generation und Schreib-Revision.
            let gen = generation
            let mark = storeWrites.revision
            let loaded = await ParentalControlStoreWork.readAll(store: store)
            guard !Task.isCancelled else { return }
            guard storeWrites.isUnchanged(since: mark) else { continue }
            apply(loaded, readInGeneration: gen)
            return
        }
    }

    private static let maxLoadRounds = 3

    /// Nur der Hintergrund sperrt (`.inactive` kennt `ParentalSession` bewusst nicht). Er widerruft
    /// außerdem jede Freigabe, jeden Kandidaten und jede laufende Operation.
    public func appEnteredBackground() {
        revokeEverythingPending()
        let next = session.applying(.appEnteredBackground)
        guard next != session else { return }
        session = next
        publishChange()
    }

    /// „Wieder sperren" (Nutzerentscheid 1): sperrt die offene Sitzung ausdrücklich, ohne den
    /// Hintergrund abzuwarten. Dieselbe Wirkung wie der Wechsel in den Hintergrund — widerruft auch
    /// jede Freigabe und jeden Kandidaten.
    public func relock() {
        appEnteredBackground()
    }

    /// Verwirft Freigaben, Kandidat und laufende Operationen (Blatt geschlossen, ohne zu speichern).
    public func cancelPendingAuthorizations() {
        revokeEverythingPending()
    }

    private func revokeEverythingPending() {
        generation += 1
        changeAuthorizedGeneration = nil
        deviceOwnerAuthorizedGeneration = nil
        candidate = nil
    }

    private func isAuthorized(_ purpose: ParentalNewPINPurpose) -> Bool {
        switch purpose {
        case .setUp: session == .noPIN
        case .change: changeAuthorizedGeneration == generation
        case .replace: deviceOwnerAuthorizedGeneration == generation
        }
    }

    // MARK: - Prüfen

    /// Prüft die PIN gegen den Speicher samt Wartezeiten. Ein Erfolg wird nur übernommen, wenn
    /// inzwischen weder Hintergrund noch Abbruch eintrat (sonst `.notAvailable`).
    /// `grantsChange` gibt bei Erfolg das Festlegen einer neuen PIN frei (`.change`).
    public func verify(_ pin: ParentalPIN, grantsChange: Bool = false) async -> ParentalVerifyOutcome {
        guard isOffered, !isBusy else { return .notAvailable }
        isBusy = true
        defer { isBusy = false }
        let gen = generation
        changeAuthorizedGeneration = nil
        let attemptTime = now()
        let store = store
        let outcome = await storeWrites.perform {
            await ParentalControlStoreWork.verify(pin: pin, store: store, now: attemptTime)
        }
        if outcome == .verified {
            guard gen == generation, !Task.isCancelled else { return .notAvailable }
            if grantsChange { changeAuthorizedGeneration = gen }
        }
        apply(outcome, at: attemptTime)
        return outcome
    }

    private func apply(_ outcome: ParentalVerifyOutcome, at time: Date) {
        switch outcome {
        case .verified:
            session = .unlocked
            waitUntil = nil
        case .wrong(_, let wait):
            waitUntil = wait.map { time.addingTimeInterval($0) }
        case .waiting(let remaining):
            waitUntil = time.addingTimeInterval(remaining)
        case .noPIN:
            session = .noPIN
            waitUntil = nil
        case .storeUnreadable:
            session = session == .unlocked ? .unlocked : .unavailable
        case .notAvailable:
            return
        }
        publishChange()
    }

    // MARK: - Neue PIN: Kandidat und Bestätigung

    /// Erste Eingabe einer neuen PIN. Braucht die Freigabe des Zwecks; die Eingabe wird sofort
    /// abseits des Hauptakteurs zu einem gesalzenen Prüfwert (Kandidat) und nur dieser bleibt liegen.
    public func beginNewPIN(
        _ pin: ParentalPIN, purpose: ParentalNewPINPurpose
    ) async -> ParentalCandidateOutcome {
        guard isOffered, isLoaded, !isBusy, isAuthorized(purpose) else { return .notAllowed }
        candidate = nil
        let gen = generation
        guard await authenticator.isDevicePasscodeSet() else { return .passcodeRequired }
        guard gen == generation, isAuthorized(purpose) else { return .notAllowed }
        isBusy = true
        defer { isBusy = false }
        guard let record = await ParentalControlStoreWork.makeRecord(for: pin),
              gen == generation, isAuthorized(purpose)
        else { return .notAllowed }
        candidate = Candidate(record: record, purpose: purpose, generation: gen)
        return .ready
    }

    /// Zweite Eingabe: Sie wird gegen den Kandidaten geprüft und, wenn sie passt, als neue PIN
    /// gespeichert. Der Kandidat ist danach in jedem Fall verbraucht.
    ///
    /// **Commit-Punkt:** das Ersetzen des PIN-Datensatzes. Der Fehlversuchszähler wird davor
    /// zurückgesetzt (`ParentalControlStoreWork.persist`); scheitert er, hat sich nichts geändert.
    /// Die Freigabe wird unmittelbar vor dem Schreiben noch einmal geprüft. Ein Speichern, das eine
    /// Sperre überholt, öffnet die Sitzung nie: Sie bleibt `.locked`.
    ///
    /// **Einrichten (B-922):** Vor der PIN wird die Liste mit beiden Sperren geschrieben (siehe
    /// `setupLockListPlan()`); eine auch frisch gelesen unlesbare oder neuere Liste bricht vor jedem
    /// Schreiben ab (`.lockListUnavailable`). Nach dem Listenschreiben wird die Freigabe erneut geprüft: Ist sie
    /// inzwischen erloschen, wird **keine** PIN gespeichert (`.notAllowed`); die verschärfte Liste
    /// bleibt stehen — das ist sicher, und ein neuer Versuch findet sie schon richtig vor.
    public func confirmNewPIN(_ pin: ParentalPIN) async -> ParentalSetupOutcome {
        guard isOffered, isLoaded, !isBusy, let pending = candidate else { return .notAllowed }
        let gen = generation
        guard pending.generation == gen, isAuthorized(pending.purpose) else {
            candidate = nil
            return .notAllowed
        }
        isBusy = true
        defer { isBusy = false }
        let matches = await ParentalControlStoreWork.matches(pin, record: pending.record)
        guard gen == generation, candidate?.generation == gen else { return .notAllowed }
        candidate = nil
        guard matches else { return .mismatch }
        guard await authenticator.isDevicePasscodeSet() else { return .passcodeRequired }
        guard gen == generation, isAuthorized(pending.purpose) else { return .notAllowed }
        if pending.purpose == .setUp, let failure = await prepareSetupLockList(generation: gen) { return failure }
        // Ein paralleles `load()` kann den Zustand ohne Generationswechsel geändert haben.
        guard gen == generation, isAuthorized(pending.purpose) else { return .notAllowed }
        let store = store
        do {
            try await storeWrites.perform { try await ParentalControlStoreWork.persist(pending.record, store: store) }
        } catch {
            return .storeFailure
        }
        changeAuthorizedGeneration = nil
        deviceOwnerAuthorizedGeneration = nil
        waitUntil = nil
        let stillCurrent = gen == generation
        session = stillCurrent ? .unlocked : .locked
        publishChange()
        return stillCurrent ? .saved : .notAllowed
    }

    // MARK: - Entfernen

    /// Entfernt die PIN nach Prüfung der alten. **Die Sperrliste bleibt.**
    public func removePIN(current: ParentalPIN) async -> ParentalVerifyOutcome {
        let gen = generation
        let check = await verify(current)
        guard check == .verified else { return check }
        guard gen == generation else { return .notAvailable }
        isBusy = true
        defer { isBusy = false }
        let store = store
        do {
            try await storeWrites.perform { try await ParentalControlStoreWork.deletePIN(store: store) }
        } catch {
            return .storeUnreadable
        }
        revokeEverythingPending()
        session = .noPIN
        waitUntil = nil
        publishChange()
        return .verified
    }

    // MARK: - „PIN vergessen?"

    /// Fragt Gerätecode oder Face ID ab. Bei Erfolg ist, solange weder Hintergrund noch Abbruch
    /// eintreten, das Festlegen einer neuen PIN (`.replace`) freigegeben; die alte PIN gilt, bis die
    /// neue gespeichert ist. Eine Antwort, die einen Widerruf überholt, wird verworfen.
    public func authenticateDeviceOwner(reason: String) async -> DeviceOwnerAuthenticationResult {
        guard isOffered, isLoaded else { return .failed }
        deviceOwnerAuthorizedGeneration = nil
        let gen = generation
        let result = await authenticator.authenticate(reason: reason)
        guard gen == generation, !Task.isCancelled else { return .cancelled }
        if result == .succeeded { deviceOwnerAuthorizedGeneration = gen }
        return result
    }
}

// MARK: - Laden übernehmen, Liste vor der ersten PIN (hier: `generation`, `storeWrites` bleiben privat)

extension ParentalControlModel {
    /// Übernimmt ein **nicht überholtes** Leseergebnis (`load()`).
    private func apply(_ loaded: ParentalControlStoreWork.LoadedState, readInGeneration gen: Int) {
        switch loaded.pin {
        case .found:
            // Eine Sperre, die während des Lesens eintrat, bleibt bestehen.
            session = session == .unlocked && gen == generation ? .unlocked : .locked
        case .notFound:
            session = .noPIN
        case .unreadable:
            session = .unavailable
        }
        applyLockList(loaded.list)
        if case .found(let state) = loaded.attempts,
           case .wait(let remaining) = PINAttemptPolicy.decision(
               failedAttempts: state.failedAttempts, lastFailure: state.lastFailure, now: now()
           ) {
            waitUntil = now().addingTimeInterval(remaining)
        } else {
            waitUntil = nil
        }
        isLoaded = true
        publishChange()
    }

    private func applyLockList(_ read: ParentalLockListRead) {
        switch read {
        case .found(let list): lockList = list; lockListHealth = .ok; lockListIsStored = true
        case .notFound: lockList = Self.fallbackList; lockListHealth = .ok; lockListIsStored = false
        case .unknownVersion: lockListHealth = .unknownVersion
        case .unreadable: lockListHealth = .unreadable
        }
    }

    /// B-922: Erst die Liste (beide Sperren an), dann die PIN; scheitert die Liste,
    /// bleibt alles. `nil`: Die PIN darf gespeichert werden; sonst das Ergebnis **ohne** PIN-Commit.
    private func prepareSetupLockList(generation gen: Int) async -> ParentalSetupOutcome? {
        // War die Liste beim Laden nicht lesbar, frisch lesen — ein vorübergehender Fehler
        // blockiert die Einrichtung sonst bis zum nächsten Laden. Dauerhaft unlesbar oder neuer: Abbruch.
        if lockListHealth != .ok {
            let fresh = await ParentalControlStoreWork.readLockList(store: store)
            guard gen == generation, isAuthorized(.setUp) else { return .notAllowed }
            applyLockList(fresh)
            publishChange()
        }
        let enabled: ContentLockList
        switch setupLockListPlan() {
        case .refuse: return .lockListUnavailable
        case .keep: return nil
        case .write(let list): enabled = list
        }
        let store = store
        do {
            try await storeWrites.perform { try await ParentalControlStoreWork.persistLockList(enabled, store: store) }
        } catch {
            return .storeFailure
        }
        lockList = enabled
        lockListIsStored = true
        publishChange()
        // Die Freigabe kann während des Listenschreibens erloschen sein: dann keine PIN.
        return gen == generation && isAuthorized(.setUp) ? nil : .notAllowed
    }
}

// MARK: - Entsperren per Face ID / Touch ID (Nachtrag 2026-11-18)

// In derselben Datei, damit `generation` privat bleibt.
extension ParentalControlModel {
    /// Welche Biometrie das PIN-Blatt anbieten darf. `.none`, solange nichts zu entsperren ist oder der
    /// Speicher nicht lesbar war (fail-closed: dann gibt es auch keinen Biometrie-Weg).
    public func availableBiometry() async -> DeviceBiometryKind {
        guard canOfferBiometrics else { return .none }
        return await authenticator.availableBiometry()
    }

    /// Entsperrt per Face ID oder Touch ID — gleichwertig zur PIN-Eingabe, aber bewusst **ohne**
    /// Nebenwirkung auf den Speicher:
    ///
    /// - Der Fehlversuchszähler und eine laufende Wartezeit bleiben unberührt. Sonst holte sich jeder
    ///   mit eingerichtetem Finger per Biometrie immer neue Freiversuche, um die PIN für „Ändern" und
    ///   „Entfernen" zu erraten. Die Wartezeit selbst sperrt Biometrie nicht: Sie bremst das Raten der
    ///   PIN, Biometrie ist ein eigener Nachweis, den das System selbst drosselt.
    /// - Es entsteht keine Freigabe für „Ändern" oder „PIN vergessen?".
    /// - Bei offener Sitzung (Jugendschutz-Seite bestätigt je Aufenthalt) ist ein Erfolg reine
    ///   Bestätigung ohne Zustandsänderung.
    /// - Eine Antwort, die Hintergrund oder Abbruch überholt, wird verworfen (`.cancelled`).
    public func unlockWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        guard canOfferBiometrics, !isBusy else { return .unavailable }
        isBusy = true
        defer { isBusy = false }
        let gen = generation
        let result = await authenticator.authenticateWithBiometrics(reason: reason, fallbackTitle: fallbackTitle)
        guard gen == generation, !Task.isCancelled else { return .cancelled }
        guard result == .succeeded else { return result }
        // Zwischen Anfrage und Antwort kann die PIN verschwunden oder der Speicher unlesbar geworden sein.
        guard canOfferBiometrics else { return .unavailable }
        if session == .locked {
            session = .unlocked
            publishChange()
        }
        return .succeeded
    }

    /// Nur eine bestehende, lesbare PIN lässt sich per Biometrie öffnen oder bestätigen.
    private var canOfferBiometrics: Bool {
        isOffered && isLoaded && (session == .locked || session == .unlocked)
    }
}

// MARK: - Sperrliste

extension ParentalControlModel {
    func changeLockList(_ change: (ContentLockList) -> ContentLockList?) async -> Bool {
        guard canEditLockList, !isBusy, let updated = change(lockList) else { return false }
        isBusy = true
        defer { isBusy = false }
        let store = store
        do {
            try await storeWrites.perform { try await ParentalControlStoreWork.persistLockList(updated, store: store) }
        } catch {
            return false
        }
        lockList = updated
        lockListIsStored = true
        publishChange()
        return true
    }
}

// MARK: - Übersicht „Inhalt" (B-906)

// In dieser Datei, weil `Sendable` aus dem Protokoll in der Datei der Klasse stehen muss.
extension ParentalControlModel: ContentOverviewLocking {
    public func removeLock(group key: HiddenGroupKey) async -> Bool { await unlock(group: key) }
}
