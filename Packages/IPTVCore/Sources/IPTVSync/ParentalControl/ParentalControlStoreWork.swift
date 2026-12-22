import Foundation

/// Blockierende Arbeit des Jugendschutz-Modells: Schlüsselbund-Zugriffe und die PBKDF2-Ableitung.
/// Jede Funktion ist `@concurrent` und läuft damit **nicht** auf dem Hauptakteur (B-876).
enum ParentalControlStoreWork {
    struct LoadedState: Sendable {
        let pin: ParentalStoreRead<PINRecord>
        let attempts: ParentalStoreRead<PINAttemptState>
        let list: ParentalLockListRead
    }

    @concurrent
    static func readAll(store: any ParentalControlStoring) async -> LoadedState {
        LoadedState(pin: store.loadPINRecord(), attempts: store.loadAttemptState(), list: store.loadLockList())
    }

    @concurrent
    static func readLockList(store: any ParentalControlStoring) async -> ParentalLockListRead {
        store.loadLockList()
    }

    @concurrent
    static func persistLockList(_ list: ContentLockList, store: any ParentalControlStoring) async throws {
        try store.saveLockList(list)
    }

    /// Entfernt PIN und Zähler. **Zähler zuerst:** Scheitert das Löschen des Zählers, ist nichts
    /// geändert und der Fehler stimmt; der Commit-Punkt ist das Löschen des PIN-Datensatzes.
    @concurrent
    static func deletePIN(store: any ParentalControlStoring) async throws {
        try store.clearAttemptState()
        try store.deletePINRecord()
    }

    /// Gesalzener Prüfwert einer neuen PIN (PBKDF2, abseits des Hauptakteurs); `nil` bei einem Fehler
    /// der Ableitung oder des Zufallssalzes.
    @concurrent
    static func makeRecord(for pin: ParentalPIN) async -> PINRecord? {
        try? PINHasher.makeRecord(for: pin)
    }

    /// Vergleicht eine Eingabe mit einem Kandidaten (konstante Zeit, abseits des Hauptakteurs).
    @concurrent
    static func matches(_ pin: ParentalPIN, record: PINRecord) async -> Bool {
        PINHasher.verify(pin, against: record)
    }

    /// Speichert den neuen PIN-Datensatz. **Commit-Punkt ist das Ersetzen des Datensatzes**; der
    /// Fehlversuchszähler wird davor zurückgesetzt. So gibt es keinen Zustand „PIN gespeichert, aber
    /// als Fehlschlag gemeldet": Scheitert das Zurücksetzen, ist nichts geändert; scheitert das
    /// Ersetzen, gilt die alte PIN (`SecItemUpdate` ist atomar). Eine alte Sperrfrist kann die neue PIN
    /// nie blockieren, weil der Zähler vor dem Commit fällt. Sicher, weil jeder Aufrufer
    /// vorher den Besitz nachgewiesen hat (alte PIN, Geräteprüfung) oder es noch keinen Zähler gibt.
    @concurrent
    static func persist(_ record: PINRecord, store: any ParentalControlStoring) async throws {
        try store.clearAttemptState()
        try store.savePINRecord(record)
    }

    /// Prüft die PIN gegen den Speicher samt Wartezeiten. Schreibt Zähler und Startpunkte.
    @concurrent
    static func verify(
        pin: ParentalPIN, store: any ParentalControlStoring, now: Date
    ) async -> ParentalVerifyOutcome {
        let record: PINRecord
        switch store.loadPINRecord() {
        case .notFound: return .noPIN
        case .unreadable: return .storeUnreadable
        case .found(let found): record = found
        }
        var state = PINAttemptState(failedAttempts: 0, lastFailure: nil)
        switch store.loadAttemptState() {
        case .unreadable: return .storeUnreadable
        case .found(let found): state = found
        case .notFound: break
        }
        if let refusal = waitingRefusal(state: state, store: store, now: now) { return refusal }
        if PINHasher.verify(pin, against: record) {
            // Ein Fehler beim Zurücksetzen ändert die Prüfung nicht; der Zähler bliebe nur stehen.
            try? store.clearAttemptState()
            return .verified
        }
        return recordFailure(state: state, store: store, now: now)
    }

    /// `.waiting`, solange eine Wartezeit läuft. Fehlt der Startpunkt oder ging die Uhr zurück,
    /// wird der neue Startpunkt gespeichert, damit die Wartezeit ab jetzt normal abläuft; scheitert
    /// das Speichern, wartet der Nutzer trotzdem, und beim nächsten Versuch beginnt sie neu.
    private static func waitingRefusal(
        state: PINAttemptState, store: any ParentalControlStoring, now: Date
    ) -> ParentalVerifyOutcome? {
        switch PINAttemptPolicy.decision(
            failedAttempts: state.failedAttempts, lastFailure: state.lastFailure, now: now
        ) {
        case .allowed:
            return nil
        case .wait(let remaining):
            return .waiting(remaining)
        case .restartWait(let start, let duration):
            try? store.saveAttemptState(PINAttemptState(failedAttempts: state.failedAttempts, lastFailure: start))
            return .waiting(duration)
        }
    }

    private static func recordFailure(
        state: PINAttemptState, store: any ParentalControlStoring, now: Date
    ) -> ParentalVerifyOutcome {
        let failed = state.failedAttempts + 1
        do {
            try store.saveAttemptState(PINAttemptState(failedAttempts: failed, lastFailure: now))
        } catch {
            // Ein Fehlversuch, der sich nicht zählen lässt, öffnet nichts: fail-closed.
            return .storeUnreadable
        }
        let penalty = PINAttemptPolicy.penalty(failedAttempts: failed)
        return .wrong(
            remainingFreeAttempts: max(0, PINAttemptPolicy.freeAttempts - failed),
            wait: penalty > 0 ? penalty : nil
        )
    }
}
