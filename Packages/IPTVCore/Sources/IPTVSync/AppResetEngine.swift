import Foundation
import os
import SwiftData
import IPTVModels

public enum AppResetError: Error, Equatable, Sendable {
    case keinFortschritt(verbleibend: Int)
    /// Die paginierte Löschung hat ihr Seitenlimit erreicht, ohne leer zu werden.
    /// Ohne diese Grenze hielte CloudKit-Nachlieferung den Prozessriegel für immer —
    /// und Aufgeben könnte nicht mehr greifen.
    case seitenlimit(verbleibend: Int)
    case keychainFailed(Int32)
    /// `domain`/`code` sind bereits an der Quelle sanitisiert (B-738, `sanitizedIdentity(of:)`):
    /// `domain` ist `nil`, sofern der ursprüngliche `NSError.domain` nicht in
    /// `UserFacingErrorText.displayableDomains` steht. Damit trägt der persistierte Marker nie
    /// Fremdtext, der eine Adresse enthalten könnte (ADR 0002) — nur eine Kennung plus Zahl.
    case stepFailed(step: AppResetStep, domain: String? = nil, code: Int = 0)
    /// Der Fortschrittszettel ließ sich nach einem leeren Bestand nicht löschen.
    /// Das ist kein gescheiterter Löschschritt — der nächste Lauf fegt erneut
    /// und versucht den Zettel noch einmal.
    case markerClearFailed
    /// Der Zettel war unlesbar. Aufgeben hat ihn beseitigt und die Sperre geöffnet.
    /// Der Bestand ist unklar; ein späterer Reset beginnt vorn.
    case unreadableMarkerAbandoned
    /// Der Zettel ist da, aber nicht lesbar. Die Sperre bleibt zu.
    /// PR 3 bietet hier nur Aufgeben, kein Wiederholen — Wiederholen wäre derselbe Lesefehler
    /// und darf nicht als gescheiterter erster Löschschritt erscheinen.
    case unreadableMarker
    /// Das ALLERERSTE Anlegen des laufenden Markers ist gescheitert (B-738) — vor jedem
    /// Löschschritt. Darf NICHT als `.stepFailed(.deleteSynced)` erscheinen: Es ist nicht
    /// „deleteSynced schlug fehl", sondern „der Reset konnte nicht einmal anfangen, sich zu
    /// merken, dass er läuft". `domain`/`code` sind sanitisiert wie bei `stepFailed`.
    case markerWriteFailed(domain: String?, code: Int)

    /// Domain/Code eines Fehlers, wie sie gefahrlos persistiert werden dürfen (ADR 0002): Nur eine
    /// bekannte, garantiert adresslose Systemdomain bleibt als Name erhalten, alles andere wird
    /// zu `nil` — der Zahlencode bleibt in jedem Fall, er kann strukturell keine Adresse tragen.
    static func sanitizedIdentity(of error: Error) -> (domain: String?, code: Int) {
        let nsError = error as NSError
        let domain = UserFacingErrorText.displayableDomains.contains(nsError.domain) ? nsError.domain : nil
        return (domain, nsError.code)
    }

    static func wrap(_ error: Error, during step: AppResetStep) -> AppResetError {
        if let error = error as? AppResetError { return error }
        if let error = error as? KeychainServiceWideDeletionError {
            switch error {
            case .failed(let status): return .keychainFailed(status)
            }
        }
        if let error = error as? SyncedPagedDeletionError {
            switch error {
            case .keinFortschritt(let remaining):
                return .keinFortschritt(verbleibend: remaining)
            case .seitenlimit(let remaining):
                return .seitenlimit(verbleibend: remaining)
            }
        }
        resetLogger.error(
            "Reset-Schritt \(step.rawValue, privacy: .public) fehlgeschlagen: \(String(describing: error), privacy: .private)"
        )
        let identity = sanitizedIdentity(of: error)
        return .stepFailed(step: step, domain: identity.domain, code: identity.code)
    }
}

private let resetLogger = Log.appReset

/// Wiederaufnehmbarer App-Reset (B-728). Jeder Schritt ist idempotent; der
/// Fortschritt liegt außerhalb der UserDefaults-Domain, die der letzte Schritt löscht.
///
/// Beim ausdrücklichen Cloud-Reset bleiben Store und Container stehen. Nur so exportiert der
/// CloudKit-Spiegel die objektweisen Löschungen der synchronisierten Typen. Der lokale B-803-Weg
/// bildet bewusst das Gegenstück: Er verwirft die lokale Replik als Ganzes, ohne Cloud-Zeilen zu
/// löschen.
///
/// **Die Zusage am Ende ist eine Nachbedingung, kein Zustand** (`AppResetStep.sweep`):
/// Der letzte Schritt wiederholt beide Löschläufe. Damit hängt „alles weg" nicht daran,
/// dass die Sperre jeden Schreiber rechtzeitig erwischt hat, sondern daran, dass nach
/// dem letzten Schritt nachweislich nichts mehr da ist. Nicht gedeckt bleibt allein die
/// CloudKit-Wiederauferstehung eines offline gebliebenen Geräts (Plan 3.4) — dagegen
/// gibt es im Paket keine Schranke.
public actor AppResetEngine {
    public static let syncedDeletionPageSize = 64
    /// Obere Schranke je synchronisiertem Typ. Nutzerdaten bleiben weit darunter;
    /// CloudKit-Nachlieferung darf den Prozessriegel nicht für immer halten.
    public static let syncedDeletionMaxPages = SyncedPagedDeletion.defaultMaxPages

    private enum AbandonOutcome {
        case idle
        case abandoned
        case clearedUnreadableMarker
    }

    let stateStore: any AppResetStateStoring
    let container: ModelContainer
    let files: any AppResetFileCleaning
    let keychain: any AppResetKeychainCleaning
    let userDefaults: any AppResetUserDefaultsCleaning
    let storeEraser: any AppResetStoreErasing
    let participants: [any AppResetQuiesceParticipating]
    let pageSize: Int
    let maxPages: Int
    private let runLock: AppResetRunLock
    /// Der Scope, mit dem der NÄCHSTE frische Lauf beginnt. Wird beim Anlegen des Markers
    /// verbraucht; ein fortgesetzter Lauf liest seinen Scope aus dem Marker.
    var pendingScope: AppResetScope?
    /// Cursor-Store des Broadcast-Schritts. `nil` heißt: Dieses Gerät kann nicht broadcasten —
    /// dann wirft der Schritt, statt eine Nachricht ohne festgeschriebenen Cursor zu senden.
    /// Ein Signal ohne vorher hochgezogenen Cursor triebe das eigene Gerät in den Selbst-Trigger.
    let cursorStore: (any ResetSignalCursorStoring)?
    /// Löscht die Präsenz-Zone (B-860). `nil`: kein Cloud-Zugang verdrahtet, der Schritt ist ein No-op.
    let presenceZone: (any AppResetPresenceZoneCleaning)?
    /// Löscht PIN und Sperrliste (B-876). `nil`: kein Jugendschutz verdrahtet, der Schritt ist ein No-op.
    let parentalControl: (any AppResetParentalControlCleaning)?
    /// Klärt die EPG-Anlegevermerke vor dem lokalen Schlüsselbundschritt (B-905 PR 5c). `nil`: nicht verdrahtet.
    let epgRecovery: (any AppResetEPGRecovering)?
    let afterStep: @Sendable (AppResetStep) async throws -> Void
    private let afterAbandonAcquire: @Sendable () async -> Void
    let afterSweepDeletes: @Sendable () throws -> Void

    public init(
        stateStore: any AppResetStateStoring,
        container: ModelContainer,
        files: any AppResetFileCleaning,
        keychain: any AppResetKeychainCleaning,
        userDefaults: any AppResetUserDefaultsCleaning,
        participants: [any AppResetQuiesceParticipating] = [],
        pageSize: Int = AppResetEngine.syncedDeletionPageSize,
        maxPages: Int = AppResetEngine.syncedDeletionMaxPages,
        runLock: AppResetRunLock = .shared,
        cursorStore: (any ResetSignalCursorStoring)? = nil,
        storeEraser: (any AppResetStoreErasing)? = nil,
        presenceZone: (any AppResetPresenceZoneCleaning)? = nil,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        epgRecovery: (any AppResetEPGRecovering)? = nil
    ) {
        self.init(
            stateStore: stateStore,
            container: container,
            files: files,
            keychain: keychain,
            userDefaults: userDefaults,
            participants: participants,
            pageSize: pageSize,
            maxPages: maxPages,
            runLock: runLock,
            cursorStore: cursorStore,
            storeEraser: storeEraser,
            presenceZone: presenceZone,
            parentalControl: parentalControl,
            epgRecovery: epgRecovery,
            afterStep: { _ in },
            afterAbandonAcquire: {},
            afterSweepDeletes: {}
        )
    }

    init(
        stateStore: any AppResetStateStoring,
        container: ModelContainer,
        files: any AppResetFileCleaning,
        keychain: any AppResetKeychainCleaning,
        userDefaults: any AppResetUserDefaultsCleaning,
        participants: [any AppResetQuiesceParticipating] = [],
        pageSize: Int = AppResetEngine.syncedDeletionPageSize,
        maxPages: Int = AppResetEngine.syncedDeletionMaxPages,
        runLock: AppResetRunLock = .shared,
        cursorStore: (any ResetSignalCursorStoring)? = nil,
        storeEraser: (any AppResetStoreErasing)? = nil,
        presenceZone: (any AppResetPresenceZoneCleaning)? = nil,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        epgRecovery: (any AppResetEPGRecovering)? = nil,
        afterStep: @escaping @Sendable (AppResetStep) async throws -> Void,
        afterAbandonAcquire: @escaping @Sendable () async -> Void = {},
        afterSweepDeletes: @escaping @Sendable () throws -> Void = {}
    ) {
        self.stateStore = stateStore
        self.container = container
        self.files = files
        self.keychain = keychain
        self.userDefaults = userDefaults
        self.storeEraser = storeEraser ?? ModelContainerReset(container: container)
        self.participants = participants
        self.pageSize = max(1, pageSize)
        self.maxPages = max(1, maxPages)
        self.runLock = runLock
        self.cursorStore = cursorStore
        self.presenceZone = presenceZone
        self.parentalControl = parentalControl
        self.epgRecovery = epgRecovery
        self.afterStep = afterStep
        self.afterAbandonAcquire = afterAbandonAcquire
        self.afterSweepDeletes = afterSweepDeletes
    }

    /// Abfragbarer Stand — auch nach einem fehlgeschlagenen Schritt.
    public func status() throws -> AppResetPersistedState {
        try loadPersistedState()
    }

    /// Setzt fort, wenn ein früherer Lauf den Marker hinterlassen hat.
    /// PR 3 muss das beim Start rufen, **bevor** Import, Heilung, Downloads
    /// oder ein Quellenwechsel anlaufen.
    @discardableResult
    public func resumeIfNeeded() async throws -> Bool {
        // Ein Lesefehler ist kein „kein Reset". Die Sperre geht zu, bevor der Fehler
        // nach oben geht — sonst arbeitet die App auf einem halb gelöschten Bestand weiter.
        let state: AppResetPersistedState
        do {
            state = try loadPersistedState()
        } catch {
            ActivityQuiesce.current.engage(.resetIncomplete)
            throw error
        }
        try rejectEmergencyMarker(state)
        guard state.isRunning else { return false }
        try await run()
        return true
    }

    /// Jeder Lesefehler ist „Zettel unlesbar" — nicht der Schritt, der zufällig als Nächstes
    /// anstünde. Aufgeben bleibt der Ausgang und liest den Store selbst.
    func loadPersistedState() throws -> AppResetPersistedState {
        do {
            return try stateStore.load()
        } catch {
            throw AppResetError.unreadableMarker
        }
    }

    /// Gibt einen steckengebliebenen Reset auf: Der Bestand bleibt unvollständig, aber die App
    /// darf wieder arbeiten (B-728).
    ///
    /// **Warum es das braucht.** Ohne diesen Weg ist ein dauerhaft scheiternder Schritt eine
    /// Sackgasse: Der Marker bleibt laufend, `resumeIfNeeded()` startet bei jedem App-Start
    /// erneut, scheitert erneut und sperrt erneut — kein Import, kein Download, kein
    /// Quellenwechsel, bei jedem Start aufs Neue.
    ///
    /// **Warum kein automatisches Aufgeben.** Die Entscheidung, mit unvollständigem Bestand
    /// weiterzuarbeiten, gehört dem Nutzer. Die Oberfläche steht ihm bei jedem Start vor der
    /// Nase; er kann diesen Knopf nicht verfehlen. Eine Grenze in der Engine nähme ihm die
    /// Wahl stillschweigend ab und löste die Schreibsperre ohne sein Einverständnis.
    ///
    /// **Was liegen bleibt, ist harmlos.** Zugänge im Schlüsselbund und Download-Dateien sind
    /// über Kennungen adressiert, die nie neu vergeben werden — sie sind toter Ballast, kein
    /// Konflikt mit später angelegten Daten. Der nächste **erfolgreiche** Reset räumt sie mit,
    /// weil jeder Lauf wieder die ganze Folge durchgeht.
    ///
    /// **Aufgeben hängt am laufenden Marker, nicht am letzten Fehler.** Ein Absturz mitten im
    /// Schritt schreibt nichts; ohne diese Regel gäbe es dann keinen Ausstieg, und jeder Start
    /// nähme denselben Schritt wieder auf. Der Fehlerzähler bleibt die Grundlage für den Text
    /// „3. Fehlversuch" — er ist nicht die Tür nach draußen.
    public func abandon() async throws {
        // `abandon()` bekommt immer Besitz. Ein `join` wäre das Ergebnis eines anderen `run()`
        // und darf hier nicht als „fertig" gelten — deshalb erneut anstehen.
        while true {
            switch await runLock.acquire(as: .abandon) {
            case .join:
                continue
            case .run:
                let outcome: AbandonOutcome
                do {
                    await afterAbandonAcquire()
                    outcome = try abandonLocked()
                } catch let error as AppResetError {
                    runLock.release(result: .failure(error), as: .abandon)
                    throw error
                } catch {
                    let mapped = AppResetError.stepFailed(step: .sweep)
                    runLock.release(result: .failure(mapped), as: .abandon)
                    throw mapped
                }
                runLock.release(result: .success(()), as: .abandon)
                // Der Zettel ist weg, die Sperre offen — der Aufrufer muss trotzdem sehen,
                // dass der Bestand unklar ist, nicht dass ein normales Aufgeben gelang.
                if outcome == .clearedUnreadableMarker {
                    throw AppResetError.unreadableMarkerAbandoned
                }
                return
            }
        }
    }

    private func abandonLocked() throws -> AbandonOutcome {
        let loaded: AppResetPersistedState
        do {
            loaded = try stateStore.load()
        } catch {
            // Fail-closed gilt für den Start. Aufgeben ist der Ausgang: den kaputten
            // Zettel beseitigen, dann die Sperre öffnen. Scheitert selbst das Löschen,
            // bleibt die Sperre zu — sonst wäre die Freigabe nach dem nächsten Start weg.
            do {
                try stateStore.clear()
            } catch {
                ActivityQuiesce.current.engage(.resetIncomplete)
                throw AppResetError.markerClearFailed
            }
            ActivityQuiesce.current.release()
            return .clearedUnreadableMarker
        }
        // Auch Aufgeben darf einen markierten Zettel nicht auf „aufgegeben" setzen: Damit wäre
        // der Ausweg (B-886) weg, ohne dass die Daten gelöscht wären.
        try rejectEmergencyMarker(loaded)
        var state = loaded
        guard state.isRunning else {
            // Kein laufender Marker, aber die Sperre könnte trotzdem noch zu sein — z. B. weil
            // ein vorheriger `run()` schon beim allerersten Marker-Speichern scheiterte (B-738,
            // `markerWriteFailed`) und `.resetIncomplete` engagierte, bevor irgendein Zettel auf
            // der Platte lag. `abandon()` ist hier der Nutzer-Ausstieg: Er hat den Ausstieg
            // gewählt, die Reason-Menge (`resetInProgress`/`resetIncomplete`) ist reset-exklusiv,
            // und `release()` ist idempotent — ein Freigeben ohne laufenden Marker kann also
            // nichts freigeben, was ein anderer Mechanismus hielt.
            ActivityQuiesce.current.release()
            return .idle
        }
        state.isRunning = false
        state.abandoned = true
        // **Zuerst die Nummer, dann der Marker** (B-743, Entscheid 12). Ein aufgegebener
        // Fernreset kommt nicht wieder — dafür muss seine Nummer als erledigt gelten, BEVOR der
        // aufgegebene Marker steht. Umgekehrt bliebe ein Fenster, in dem der Marker schon
        // „aufgegeben" sagt, die Nummer aber noch offen ist; ein Absturz darin böte den
        // Vorgang beim nächsten Start erneut an.
        //
        // Fail-closed: Scheitert das Schreiben, wirft dieser Weg und die Sperre bleibt zu. Ein
        // „aufgegeben", das den Neustart nicht überlebt, wäre schlimmer als eine Fehlermeldung.
        try commitCursorOnAbandon(state: state)
        // **Erst festschreiben, dann freigeben.** Ein nicht gespeichertes Aufgeben stünde beim
        // nächsten Start wieder als laufender Reset da und sperrte erneut — der Nutzer soll
        // dann den Speicherfehler sehen und nicht eine Freigabe, die den Neustart nicht überlebt.
        try stateStore.save(state)
        ActivityQuiesce.current.release()
        return .abandoned
    }

    public func run() async throws {
        switch await runLock.acquire(as: .run) {
        case let .join(result):
            try result.get()
        case .run:
            do {
                try await runLocked()
                runLock.release(result: .success(()), as: .run)
            } catch let error as AppResetError {
                runLock.release(result: .failure(error), as: .run)
                throw error
            } catch {
                let mapped = AppResetError.wrap(error, during: .deleteSynced)
                runLock.release(result: .failure(mapped), as: .run)
                throw mapped
            }
        }
    }

    /// Legt den laufenden Marker frisch an. Eigene Funktion statt inline in `runLocked()`
    /// (B-738): Ein Fehlschlag HIER hat eine andere Bedeutung als jeder spätere Löschschritt-
    /// Fehler — es ist noch nichts gelöscht, der Reset hat nicht einmal angefangen, sich zu
    /// merken, dass er läuft. Deshalb ein eigenes `AppResetError.markerWriteFailed` statt der
    /// pauschalen `.stepFailed(.deleteSynced)`-Etikettierung, die `run()`s äußerer Catch für
    /// jeden nicht klassifizierten Fehler vergibt.
    func beginFreshRun() throws -> AppResetPersistedState {
        let state = AppResetPersistedState(
            isRunning: true, lastCompletedStep: nil, scope: pendingScope
        )
        do {
            try stateStore.save(state)
        } catch {
            // Die Sperre bleibt ohnehin zu (s. `runLocked()`, vor dem Laden schon engagiert);
            // das erneute `engage()` hier ist defensiv, wie an den übrigen Fehlerausgängen.
            ActivityQuiesce.current.engage(.resetIncomplete)
            // **Derselbe private Log wie in `wrap()`** — und hier besonders wichtig: Dieser Pfad
            // ist der einzige, auf dem der Originalfehler sonst spurlos verschwände. Die Karte
            // zeigt nur die sanitisierte Zahl; wer die tvOS-Ursache sucht, braucht den Wortlaut.
            resetLogger.error(
                "Reset-Marker konnte nicht angelegt werden: \(String(describing: error), privacy: .private)"
            )
            let identity = AppResetError.sanitizedIdentity(of: error)
            throw AppResetError.markerWriteFailed(domain: identity.domain, code: identity.code)
        }
        return state
    }
}
