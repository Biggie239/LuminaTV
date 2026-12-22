import Synchronization
import Foundation
import IPTVModels
import IPTVSync
import SwiftData

/// **Der eine Besitzer der MDBList-Anbindung** (B-909, Plan 4, 5, 8.1 und 17).
///
/// **Invariante (oberstes Ziel):** Es gibt genau **einen** Actor, der allein Verbindungszustand,
/// Schlüsselwechsel, Aufräumen, Kontozustand, Tageszähler, Plätze und den Wertungsspeicher besitzt — mit
/// eigenem `ModelContext`. **Jede Mutation geschieht in einem synchronen Abschnitt ohne `await`, der
/// unmittelbar davor prüft, ob sie noch gilt.** Ein `await` gibt es nur für
/// - den Netzabruf,
/// - die Verweildauer vor einem Titelabruf und
/// - das Warten auf einen Platz.
///
/// Nach jedem `await` wird neu geprüft, bevor irgendetwas geschrieben oder zurückgegeben wird. Damit gibt es
/// keine Nachweise, die über Actor-Grenzen wandern, keine parallelen Aufräumer und keine zwei Kontexte auf
/// dieselbe Tabelle — die Rennen (alter Schreibvorgang überlebt das Trennen, überholter
/// Abgleich, überholte Probe, doppeltes Aufräumen) sind strukturell ausgeschlossen, nicht nur einzeln gestopft.
///
/// **Wer prüft was.**
/// - *Gilt der Vorgang noch?* `MDBListScope` (Verbindungs-Epoche `connectionEpoch`, Reset-Epoche
///   `ActivityQuiesce.epoch`, Abdruck) plus „keine Reset-Sperre, kein ausstehendes Aufräumen“ (`isCurrent`).
///   Die Verbindungs-Epoche steigt bei jedem erfolgreichen `connect`, jedem `disconnect` und jeder von
///   `reconcile` beobachteten Änderung — im selben synchronen Abschnitt wie die Änderung. Zusätzlich zählt
///   `mdblistKeyGeneration` persistent (nur für die Oberfläche).
/// - *Darf geschrieben werden?* Jeder Abschnitt läuft in `ActivityQuiesce.performGuardedWrite(sinceEpoch:)`:
///   Ein Katalog-Reset wartet auf ihn und kann ihn nicht halb sehen; nach einer Sperre wird nichts mehr
///   geschrieben.
/// - *Was ist mit dem Aufräumen?* Der Merker `mdblistPendingCleanup` wird nur hier gelesen und nur nach einem
///   **im selben Abschnitt** bestätigten Löschen entfernt.
///
/// **Gespeichert** (`UserDefaults`): der UTC-Tageszähler des Geräts (übersteht „MDBList trennen“), der
/// Kontozustand **eines** Abdrucks (wird beim Trennen gelöscht), der zuletzt gesehene Abdruck, die
/// Schlüssel-Generation und der Merker. Fehlerpausen je Titel, der Fehlerzähler und Probe-Pausen leben nur im
/// Arbeitsspeicher. Die Defaults-Schlüssel stehen in `SourceScopedDefaultsReset.preservedKeys`.
///
/// **Die App hält genau eine Instanz** und reicht sie an Einstellungen und Detailseiten weiter (PR 2/3).
/// Zwei Instanzen hätten zwei Kontexte, zwei Platzzähler und zwei Epochen und höben die Zusage auf.
/// **Nicht verdrahtet** bis PR 2.
///
/// **Entscheidung und Buchung in einem Schritt:** Nach dem Warten auf einen Platz laufen Entscheidung,
/// Belegung von Platz und Titel und das Erhöhen des Tageszählers ohne `await` dazwischen.
///
/// **Zeit:** Im laufenden Prozess gelten monotone Fristen; die Server-Pause steht zusätzlich als
/// Wanduhrzeit im Kontozustand und wird nach einem Neustart daraus wiederhergestellt. Ein Uhr-Rücksprung
/// lässt die ursprüngliche Dauer ab jetzt neu laufen; jede Pause ist auf 24 Stunden und 5 Minuten ab dem
/// Setzen gedeckelt. **Kein Stundendeckel** wie beim TMDB-Vorbild.
///
/// **Kein Logger** — der Schlüssel gibt vollen Zugriff auf das MDBList-Konto (ADR 0002/0014).
///
/// Der Actor ist von Hand als `ModelActor` ausgeschrieben (wie es `@ModelActor` täte), weil er Abhängigkeiten
/// mitbringt, die das Makro nicht kennt.
public actor MDBListService: ModelActor {
    /// Der zuletzt gesehene Abdruck (kein Geheimnis). Gerätelokal; übersteht das quellenbezogene Aufräumen
    /// (`SourceScopedDefaultsReset.preservedKeys`).
    public static let lastSeenFingerprintKey = "mdblistLastSeenFingerprint"

    /// Merker „Aufräumen nach dem Trennen steht aus“. Gerätelokal und beim quellenbezogenen Zurücksetzen
    /// erhalten — sonst würden alte Wertungen wieder sichtbar.
    public static let pendingCleanupKey = "mdblistPendingCleanup"

    /// Wartezeit vor dem Netzabruf an Stellen, an denen Titel von selbst wechseln (Start-Bühne): schnelles Durchblättern
    /// kostet nichts. Eine geöffnete Detailseite wartet nicht (`dwell: 0`, B-972).
    public static let dwellTime: TimeInterval = 0.5

    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor

    let transport: MDBListTransport
    let keyStore: any CredentialStoring
    /// `UserDefaults` ist dokumentiert threadsicher, aber nicht als `Sendable` markiert.
    nonisolated(unsafe) let defaults: UserDefaults
    let clock: MDBListClock
    /// Test-Naht: läuft vor jedem Löschen der Zeilen und kann einen Speicherfehler vortäuschen. Produktiv `nil`.
    let beforeRemovingRows: (@Sendable () throws -> Void)?

    // MARK: Verbindung

    /// Siehe Doc-Kommentar. Nur im Arbeitsspeicher; ein neuer Prozess beginnt ohne laufende Vorgänge.
    var connectionEpoch: UInt64 = 0
    /// Zählt jeden `connect`, jeden `disconnect` und jeden von `reconcile` beobachteten Wechsel. Wer nach einem
    /// `await` einen anderen Wert sieht, ist überholt.
    var operationTicket: UInt64 = 0

    // MARK: Zugang (Plätze, Pausen)

    struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    /// Die monotone Frist zu einer gespeicherten Pause (Quelle: genau dieser Datensatz).
    struct PauseMemo {
        var fingerprint: String
        var record: MDBListServerPause
        var deadline: TimeInterval
    }

    struct ProbePause {
        var deadline: TimeInterval
        var isDailyLimit: Bool
    }

    var running = 0
    var waiters: [Waiter] = []
    var nextWaiterID: UInt64 = 0
    var titlesInFlight: Set<MDBListTitleKey> = []
    var titleCooldowns: [MDBListTitleKey: TimeInterval] = [:]
    var consecutiveFailures = 0
    var generalCooldownUntil: TimeInterval?
    var pauseMemo: PauseMemo?
    /// Pausen für Schlüssel, die noch nicht gespeichert sind (Verbinden): nie in den Defaults, damit ein
    /// gescheiterter Verbindungsversuch den Zustand des bisherigen Schlüssels nicht ersetzt.
    var probePauses: [String: ProbePause] = [:]

    // MARK: Titelabrufe

    /// Was ein geteilter Abruf ergeben hat.
    enum FetchOutcome: Sendable {
        case fresh(ExternalRatings)
        case unknown
        /// Kein neuer Stand (Verweigerung, Fehler): der gespeicherte, auch veraltete, gilt.
        case fallback
        /// Nicht gespeichert (Vorgang überholt, Speicher verweigert): kein Ergebnis.
        case discarded
    }

    /// Ein geteilter Abruf gehört zu Titel **und** Vorgangsnachweis: Kein Beitritt zu einem Abruf aus einer
    /// früheren Verbindung oder von vor einem Reset.
    struct FlightKey: Hashable {
        let title: MDBListTitleKey
        let scope: MDBListScope
    }

    /// Ein laufender geteilter Abruf. `interest` zählt die Aufrufer, die noch auf ihn warten; fällt sie auf null, bevor
    /// der Abruf seinen Platz bekommen hat, geht er nicht mehr ins Netz (B-974 Teil 2: Schlüssel und Titel gehen nur
    /// für einen noch gewollten Abruf hinaus).
    struct Flight {
        let id: UInt64
        /// Erst nach dem Start gesetzt; der Eintrag steht schon vorher, damit der Abruf ihn bei seiner Zulassung findet,
        /// gleich wann er anläuft.
        var task: Task<FetchOutcome, Never>?
        /// Eine Zulassung je wartendem Aufrufer. Sein Abbruch widerruft sie **synchron** (im Abbruch selbst, ohne
        /// Umweg über einen weiteren Task) — die Versandentscheidung sieht den Widerruf also immer.
        var waiters: [MDBListInterest]

        var interest: Int { waiters.count { !$0.isRevoked } }
    }

    var flights: [FlightKey: Flight] = [:]
    var nextFlightID: UInt64 = 0
    /// Für Tests: wie oft ein Aufrufer einem schon laufenden Abruf beigetreten ist.
    private(set) var sharedJoins = 0

    init(
        modelContainer: ModelContainer,
        defaults: UserDefaults = .standard,
        transport: MDBListTransport = .live,
        keyStore: any CredentialStoring = MDBListKeyConfiguration.liveStore,
        clock: MDBListClock = .live,
        beforeRemovingRows: (@Sendable () throws -> Void)? = nil
    ) {
        let context = ModelContext(modelContainer)
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        self.modelContainer = modelContainer
        self.defaults = defaults
        self.transport = transport
        self.keyStore = keyStore
        self.clock = clock
        self.beforeRemovingRows = beforeRemovingRows
    }

    /// Produktiver Dienst über dem lokalen Container. **Eine Instanz je Prozess; keine Aufrufstelle** bis PR 2.
    public static func live(modelContainer: ModelContainer) -> MDBListService {
        MDBListService(modelContainer: modelContainer)
    }

    // MARK: - Hilfen für alle Abschnitte (synchron)

    func readKey() -> MDBListKeyConfiguration.Reading {
        MDBListKeyConfiguration.read(store: keyStore)
    }

    var isCleanupPending: Bool {
        defaults.bool(forKey: Self.pendingCleanupKey)
    }

    var table: MDBListRatingsTable {
        MDBListRatingsTable(context: modelContext)
    }

    /// Erfasst den Vorgangsnachweis für einen gelesenen Schlüssel.
    func capture(_ key: MDBListKeyConfiguration.StoredKey) -> MDBListScope {
        MDBListScope(
            connectionEpoch: connectionEpoch, resetEpoch: ActivityQuiesce.current.epoch,
            fingerprint: key.fingerprint
        )
    }

    /// Gilt der Vorgang noch? Verbindungs-Epoche und Reset-Epoche unverändert, keine Reset-Sperre, kein
    /// ausstehendes Aufräumen, und im Schlüsselbund liegt noch derselbe Schlüssel. Ein nicht lesbarer
    /// Schlüsselbund gilt **nicht** (nichts schreiben, wenn der Stand unklar ist).
    func isCurrent(_ scope: MDBListScope) -> Bool {
        guard scope.connectionEpoch == connectionEpoch, !isCleanupPending else { return false }
        let quiesce = ActivityQuiesce.current
        guard quiesce.epoch == scope.resetEpoch, quiesce.blockReason == nil else { return false }
        guard case .present(let key) = readKey(), key.fingerprint == scope.fingerprint else { return false }
        return true
    }

    /// **Der Schreibabschnitt eines Vorgangs:** `body` läuft nur, wenn der Nachweis gilt, und nur im
    /// zugelassenen Block — ein Reset wartet darauf, und nach einer Sperre läuft nichts mehr. `false`: nichts
    /// geschrieben. `body` hat kein `await` und darf es nicht haben.
    @discardableResult
    func write(in scope: MDBListScope, _ body: () throws -> Void) rethrows -> Bool {
        var ran = false
        try ActivityQuiesce.current.performGuardedWrite(sinceEpoch: scope.resetEpoch) {
            guard isCurrent(scope) else { return }
            ran = true
            try body()
        }
        return ran
    }

    /// Löscht alle Zeilen und räumt danach den Merker ab. **Nur in einem zugelassenen Abschnitt aufrufen.**
    /// `true`, wenn die Zeilen nachweislich gelöscht sind (der Merker steht dann nicht mehr); bei einem Fehler
    /// bleibt der Merker, wie er war.
    func removeRatingsAndClearMarker() -> Bool {
        do {
            try beforeRemovingRows?()
            try table.removeAll()
        } catch {
            return false
        }
        defaults.removeObject(forKey: Self.pendingCleanupKey)
        return true
    }

    /// Versucht ein ausstehendes Aufräumen in einem eigenen zugelassenen Abschnitt. `true`, wenn danach nichts
    /// mehr aussteht.
    @discardableResult
    func retryPendingCleanup() -> Bool {
        guard isCleanupPending else { return true }
        var cleaned = false
        ActivityQuiesce.current.performGuardedWrite(sinceEpoch: ActivityQuiesce.current.epoch) {
            cleaned = removeRatingsAndClearMarker()
        }
        return cleaned
    }

    /// Alles, was ein Vorgang über den Schlüssel wusste, ist ungültig: Epoche und Karte steigen, laufende
    /// Probe-Pausen und die gemerkte Server-Pause fallen. **Nur in einem zugelassenen Abschnitt aufrufen.**
    func invalidateOperations() {
        connectionEpoch &+= 1
        operationTicket &+= 1
        probePauses.removeAll()
        pauseMemo = nil
    }

    // MARK: - Für Tests

    var runningCount: Int { running }
    var waitingCount: Int { waiters.count }

    func dayCount() -> Int {
        let today = MDBListDayCounter.utcDay(of: clock.wall())
        return MDBListDayCounter.read(defaults: defaults)?.effectiveCount(on: today) ?? 0
    }

    func noteSharedJoin() {
        sharedJoins += 1
    }
}

/// Die widerrufbare Zulassung eines Aufrufers an einem geteilten Titelabruf (B-974 Teil 2). Threadsicher: Der Widerruf
/// läuft im Abbruch-Handler, gelesen wird im Dienst.
final class MDBListInterest: Sendable {
    private let revoked = Mutex(false)

    func revoke() { revoked.withLock { $0 = true } }
    var isRevoked: Bool { revoked.withLock { $0 } }
}
