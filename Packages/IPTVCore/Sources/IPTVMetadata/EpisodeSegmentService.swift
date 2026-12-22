import Foundation
import IPTVModels
import IPTVSync
import SwiftData

/// **Der eine Besitzer der Abschnitts-Anbindung** (B-907, Plan 3.3, 3.4, 5 und 11) — Muster `MDBListService`.
///
/// **Invariante:** Es gibt genau **einen** Actor, der Tageszähler, Pausen, den Platz und die Tabelle besitzt —
/// mit eigenem `ModelContext`. **Jede Mutation geschieht in einem synchronen Abschnitt ohne `await`, der
/// unmittelbar davor prüft, ob sie noch gilt** (`ActivityQuiesce.performGuardedWrite`). Ein `await` gibt es
/// nur für das Warten auf den Platz und für den Netzabruf.
///
/// **K2 — eine Sendestelle.** Der einzige Weg ins Netz ist `fetch` weiter unten. Dort laufen alle Prüfungen:
/// - *Freigabe* (A2): `EpisodeSegmentFetchPermit` wird vor der Zulassung und vor dem Schreiben der Antwort
///   gefragt; der Start des Transportauftrags läuft **atomar unter ihr** (`Call.start`). Widerrufen heißt:
///   kein Transportauftrag bzw. kein Schreiben, Ergebnis `nil`.
/// - *Zugang* (`IntroDBGateDecision`): Schalter, Netzstatus (A7), Server-Pause, Tagesdeckel, Fehlerpausen,
///   Gleichzeitigkeit. Entscheidung und Buchung des Tageszählers stehen in demselben Abschnitt vor dem Senden.
/// - *Gültigkeit der Daten* (`IntroDBFreshness`): Eine frische Zeile gleicher Referenz löst keinen Abruf aus.
///
/// **A5 — Marken nur bei identischer Referenz.** Gelesen werden gespeicherte Marken nur, wenn die volle
/// Referenz des Starts mit der gespeicherten übereinstimmt. Ein Start mit **anderer** Referenz ersetzt die
/// Bindung sofort (`bind`), auch wenn sein Abruf später scheitert. Ein Start ohne Kontext liest die
/// gespeicherte Bindung (nur vertrauenswürdige Starts binden überhaupt). Eine Antwort wird nur geschrieben,
/// wenn die Zeile im Schreibabschnitt noch zu **derselben** Referenz gehört.
///
/// **Fehler löschen nie Marken.** Netz-, Format- und Statusfehler buchen nur Pausen; die gespeicherten Marken
/// bleiben nutzbar (bei gleicher Referenz), auch veraltete.
///
/// **Die App hält genau eine Instanz** (Plan 3.4). Zwei Instanzen hätten zwei Kontexte, zwei Plätze und zwei
/// Zähler im Arbeitsspeicher. **Nicht verdrahtet** bis PR 5.
///
/// **Kein Logger** — die Adresse verriete die laufende Serie. Der Actor ist von Hand als `ModelActor`
/// ausgeschrieben (wie es `@ModelActor` täte), weil er Abhängigkeiten mitbringt, die das Makro nicht kennt.
public actor EpisodeSegmentService: ModelActor {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor

    let client: IntroDBClient
    /// `UserDefaults` ist dokumentiert threadsicher, aber nicht als `Sendable` markiert.
    nonisolated(unsafe) let defaults: UserDefaults
    let clock: MDBListClock
    /// Der Schalter „Überspringen-Knopf anzeigen“. Gelesen wird er **im Wirkungsabschnitt** (`perform`), unter der
    /// Fenstersperre; sein Schreiber nimmt dieselbe Sperre (`EpisodeSegmentClearance.writeSwitch`).
    let isEnabled: @Sendable () -> Bool
    /// **Das eine Freigabefenster** (B-907 PR 5b): Netz (A7), Vordergrund und bestätigte Quelle. Eine Wirkung
    /// geschieht nur **in** `clearance.perform`; `isOpen` ist eine Abkürzung, die nur ablehnen darf.
    let clearance: any EpisodeSegmentClearing
    /// Läuft unmittelbar vor jedem Speichern im Commit; Tests erzwingen damit einen gescheiterten Save. Ab Werk
    /// ohne Wirkung.
    let beforeSave: @Sendable () throws -> Void
    /// Läuft vor dem Lesen des Tabellen-Inventars in `purgeRemovedSources`; Tests erzwingen damit einen
    /// gescheiterten Lesezugriff. Ab Werk ohne Wirkung.
    let beforeInventory: @Sendable () throws -> Void

    // MARK: Zugang (Platz, Pausen) — nur Arbeitsspeicher

    struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    var running = 0
    var waiters: [Waiter] = []
    var nextWaiterID: UInt64 = 0
    var episodeCooldowns: [EpisodeSegmentReference: TimeInterval] = [:]
    var consecutiveFailures = 0
    var generalCooldownUntil: TimeInterval?
    private var didPrune = false

    /// Schlüssel einer Folge im Speicher.
    struct StreamKey: Hashable {
        let sourceID: UUID
        let streamID: String
    }

    /// Bindung einer Folge an eine Referenz samt **Bindungsnummer** (A5).
    struct Binding {
        let reference: EpisodeSegmentReference
        let number: UInt64
    }

    /// **Jüngste Bindung je Folge** (A5): Ein Auftrag gilt nur, solange seine Bindungsnummer die aktuelle
    /// seines Streams ist. Die Nummer steigt nur bei geänderter Referenz, so bleibt bei A→B→A der erste
    /// A-Auftrag überholt, und zwei Aufträge gleicher Referenz teilen sich Zeile und Abruf. Nur Arbeitsspeicher
    /// und **nie geleert**: Eine Bindung schützt nach einem gescheiterten Wechsel auch die
    /// veraltete Zeile; ein Eintrag je in diesem Prozess gestarteter Folge kostet nur wenige Bytes. `purge`
    /// entfernt die Einträge einer Quelle. Restrisiko: Nach einem gescheiterten Wechsel-Save und einem Neustart
    /// gilt die alte Zeile für Starts ohne Kontext wieder.
    var bindings: [StreamKey: Binding] = [:]
    var nextBindingNumber: UInt64 = 0
    /// **Ungültige Zeilen**: Scheitert das Speichern eines Wechsels, bleibt die alte Zeile
    /// physisch stehen. Sie gilt in diesem Prozess als entwertet — weder frisch noch lesbar, auch nach einem
    /// Rückwechsel —, bis eine neue Antwort sie erfolgreich ersetzt oder `purge` die Quelle räumt.
    var retiredRows: Set<StreamKey> = []

    init(
        modelContainer: ModelContainer,
        defaults: UserDefaults = .standard,
        transport: IntroDBTransport = .live,
        clock: MDBListClock = .live,
        isEnabled: @escaping @Sendable () -> Bool,
        clearance: any EpisodeSegmentClearing,
        beforeSave: @escaping @Sendable () throws -> Void = {},
        beforeInventory: @escaping @Sendable () throws -> Void = {}
    ) {
        let context = ModelContext(modelContainer)
        // Gespeichert wird nur am Commit-Punkt unter der Widerrufssperre, nie automatisch.
        context.autosaveEnabled = false
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        self.modelContainer = modelContainer
        self.defaults = defaults
        self.client = IntroDBClient(transport: transport)
        self.clock = clock
        self.isEnabled = isEnabled
        self.clearance = clearance
        self.beforeSave = beforeSave
        self.beforeInventory = beforeInventory
    }

    /// Produktiver Dienst über dem lokalen Container. **Eine Instanz je Prozess; keine Aufrufstelle** bis PR 5.
    public static func live(
        modelContainer: ModelContainer,
        isEnabled: @escaping @Sendable () -> Bool,
        clearance: EpisodeSegmentClearance
    ) -> EpisodeSegmentService {
        EpisodeSegmentService(modelContainer: modelContainer, isEnabled: isEnabled, clearance: clearance)
    }

    var table: EpisodeSegmentsTable {
        EpisodeSegmentsTable(context: modelContext)
    }

    // MARK: - Ohne Netz

    /// Die gespeicherten Marken — ohne Netz. Leer ohne Zeile, ohne Marken, bei entfernter Quelle, bei
    /// **anderer** Referenz als gespeichert, bei Schalter aus und bei widerrufener Freigabe. Ohne Referenz
    /// (Start ohne Kontext) gilt die gespeicherte Bindung, wenn sie aus einem vertrauenswürdigen Start stammt.
    public func stored(for request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit) -> EpisodeSegmentDelivery {
        let ticket = open(request, permit: permit)
        prepareIfNeeded(ticket)
        return deliver(ticket, .stored)
    }

    /// Räumt alle Zeilen einer Quelle (zum Beispiel nach dem Entfernen der Quelle) und **entwertet laufende
    /// Aufträge** dieser Quelle hart (ihre Bindungen entfallen). Ein Speicherfehler lässt die Zeilen stehen; sie
    /// bleiben dann unsichtbar, solange das Fenster die Quelle nicht (mehr) bestätigt.
    @discardableResult
    public func purge(sourceID: UUID) -> Bool {
        // Laufende Aufträge sofort entwerten; Sperrvermerke erst nach bestätigtem Löschen aufheben,
        // sonst würde eine stehengebliebene alte Zeile wieder lesbar.
        bindings = bindings.filter { $0.key.sourceID != sourceID }
        let quiesce = ActivityQuiesce.current
        var done = false
        quiesce.performGuardedWrite(sinceEpoch: quiesce.epoch) {
            done = (try? table.remove(sourceID: sourceID)) != nil
        }
        if done { retiredRows = retiredRows.filter { $0.sourceID != sourceID } }
        return done
    }

    /// Räumt alle Quellen, die nicht mehr in `known` stehen (B-907 PR 5a, G5). Waisen sind die Vereinigung aus den
    /// Quellen der Tabelle, der laufenden Bindungen und der entwerteten Zeilen — also auch eine Quelle mit
    /// laufendem Erstabruf, aber ohne Zeile. Je Waise läuft `purge(sourceID:)`; scheitert dessen Löschen, bleiben
    /// die Zeilen unsichtbar (Fenster, `retiredRows`). Das Ergebnis meldet, **ob die Räumung vollständig
    /// war** (PR 5b): Ein Lesefehler im Tabellen-Inventar oder ein gescheitertes Löschen heißt „unvollständig“, und
    /// der Aufrufer versucht es erneut. Bei einem Lesefehler räumt der Aufruf nur Bindungen und entwertete Zeilen.
    @discardableResult
    public func purgeRemovedSources(known: Set<UUID>) -> EpisodeSegmentPurgeResult {
        var orphans = Set(bindings.keys.map(\.sourceID)).union(retiredRows.map(\.sourceID))
        var isComplete = true
        do {
            try beforeInventory()
            orphans.formUnion(try table.sourceIDs())
        } catch {
            isComplete = false
        }
        orphans.subtract(known)
        var purged = 0
        for orphan in orphans {
            if purge(sourceID: orphan) { purged += 1 } else { isComplete = false }
        }
        return EpisodeSegmentPurgeResult(purged: purged, isComplete: isComplete)
    }

    // MARK: - Mit Auffrischung

    /// Der danach beste Stand: frisch abgerufen, sonst gespeichert (bei gleicher Referenz), sonst leer. Wirft
    /// nie. Die Marken sind versiegelt: Der Aufrufer entnimmt sie nur über `apply`, also nur, solange Freigabe
    /// und Reset-Epoche noch gelten.
    public func segments(for request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit) async -> EpisodeSegmentDelivery {
        var ticket = open(request, permit: permit)
        prepareIfNeeded(ticket)
        // Ohne Kontext nur der Speicher; es geht nie etwas ins Netz.
        guard let reference = request.reference else { return deliver(ticket, .stored) }
        // A5: Eine andere Referenz entwertet die alten Marken sofort — vor jedem `await`.
        guard let number = enter(ticket, reference: reference) else { return deliver(ticket, .none) }
        ticket.binding = number
        return deliver(ticket, await resolve(ticket, reference: reference))
    }

    // MARK: - Ablauf eines Auftrags

    /// Was am Ende ausgegeben werden soll; nur `deliver` packt Marken ein.
    enum Candidate {
        case none
        /// Die gespeicherten Marken gleicher Referenz (auch veraltete).
        case stored
        /// Eben abgerufen bzw. frisch gespeichert; `nil` heißt „nichts gefunden“.
        case fetched(EpisodeSegments?)
    }

    private func resolve(_ ticket: Ticket, reference: EpisodeSegmentReference) async -> Candidate {
        if case .fresh(let segments) = freshness(of: ticket.request, reference: reference) { return .fetched(segments) }
        // A7: Offline wartet nicht auf den Platz eines fremden Abrufs; beim Start wird das Netz erneut geprüft.
        // Nur eine Abkürzung: Entscheiden tut das Fenster in `perform`.
        guard clearance.isOpen(.network, sourceID: ticket.request.sourceID) else { return .stored }
        do {
            try await acquireSlot()
        } catch {
            return .none
        }
        let result = await send(ticket, reference: reference)
        releaseSlot()
        guard let result else { return .stored }
        return settle(ticket, reference: reference, result: result)
    }

    /// **Die eine Sendestelle (K2).** Gate-Entscheidung, Buchung des Tageszählers und Start des Auftrags sind
    /// **ein** Commit in `perform`: unter Reset-Schutz, Widerrufssperre, Bindungsnummer und den Pegeln. `nil`:
    /// nichts gesendet (überholt, widerrufen, Reset, Schalter aus, offline, Deckel, Pause, Frische).
    private func send(_ ticket: Ticket, reference: EpisodeSegmentReference) async -> Result<IntroDBOutcome, Error>? {
        // Inzwischen von einem anderen Auftrag gleicher Referenz aufgefrischt.
        if case .fresh = freshness(of: ticket.request, reference: reference) { return nil }
        // Vorbereiten vor `perform`, nie darin (ein Test-Haken darf hier einen Reset auslösen).
        guard let call = try? client.prepare(for: reference) else { return nil }
        let now = clock.wall()
        let mono = clock.monotonic()
        var started = false
        _ = perform(ticket, need: .network, stage: {
            guard IntroDBGateDecision.denial(
                for: decisionInputs(for: reference, sourceID: ticket.request.sourceID, now: now, mono: mono)
            ) == nil
            else { throw EpisodeSegmentRefusal() }
        }, commit: {
            bookCall(on: now)
            call.start()
            started = true
        })
        guard started else { return nil }
        do {
            return .success(try await call.outcome())
        } catch {
            return .failure(error)
        }
    }

    /// Verbuchen der Antwort — ohne `await`. Ein Abbruch bucht nichts und schreibt nichts. Pausen sind Wissen
    /// über die Gegenstelle und gelten auch für überholte Antworten, nicht aber nach einem Reset.
    private func settle(
        _ ticket: Ticket, reference: EpisodeSegmentReference, result: Result<IntroDBOutcome, Error>
    ) -> Candidate {
        guard !Task.isCancelled else { return .none }
        let now = clock.wall()
        let mono = clock.monotonic()
        ticket.quiesce.performGuardedWrite(sinceEpoch: ticket.epoch) {
            switch result {
            case .success: noteSuccess(reference)
            case .failure(let error): noteFailure(error, reference: reference, now: now, mono: mono)
            }
        }
        guard case .success(let outcome) = result else { return .stored }
        let request = ticket.request
        // Die frisch geholte Antwort wird nur gespeichert und ausgegeben, solange das Fenster **im Commit** für das
        // Netz offen ist (online, Vordergrund, Quelle bestätigt, Schalter an): Trifft sie im Hintergrund ein, verfällt
        // sie. Geprüft wird unter der Fenstersperre, in der auch gespeichert wird — ein Wechsel kann
        // also nie zwischen Prüfung und Save fallen, und ein Schließer wartet auf den Save. Reines Lesen aus dem
        // Speicher (`deliver(.stored)`) braucht kein Netzfenster.
        let stored = perform(ticket, need: .network, stage: {
            try table.stage(
                outcome, sourceID: request.sourceID, streamID: request.streamID, reference: reference, fetchedAt: now
            )
        }, commit: {
            try beforeSave()
            try modelContext.saveUnlessResetting()
            // Eine neue Antwort ersetzt die Zeile: Eine frühere Entwertung entfällt.
            retiredRows.remove(StreamKey(sourceID: request.sourceID, streamID: request.streamID))
        })
        // Fehler löschen nie Marken: Scheitert das Speichern, gelten die gespeicherten gleicher Referenz.
        return stored ? .fetched(Self.presentable(outcome)) : .stored
    }

    /// Der eine Ausgang: Marken werden nur hier und nur über `perform` eingepackt.
    private func deliver(_ ticket: Ticket, _ candidate: Candidate) -> EpisodeSegmentDelivery {
        var segments: EpisodeSegments?
        switch candidate {
        case .none:
            break
        case .fetched(let fetched):
            _ = perform(ticket, commit: { segments = fetched })
        case .stored:
            var cached: EpisodeSegments?
            _ = perform(ticket, stage: { cached = readStored(ticket.request) }, commit: { segments = cached })
        }
        return EpisodeSegmentDelivery(
            segments: segments, permit: ticket.permit, quiesce: ticket.quiesce, epoch: ticket.epoch
        )
    }

    // MARK: - Lesen (synchron)

    private func readStored(_ request: EpisodeSegmentRequest) -> EpisodeSegments? {
        guard !isRetired(request),
              let row = try? table.stored(sourceID: request.sourceID, streamID: request.streamID) else { return nil }
        // Eine Zeile, die nach einem gescheiterten Wechsel noch die alte Referenz trägt, gilt nicht (A5).
        if let bound = boundReference(request), row.reference != bound { return nil }
        if let reference = request.reference {
            guard row.reference == reference else { return nil }
        } else {
            guard row.boundFromTrustedContext else { return nil }
        }
        return row.segments.isEmpty ? nil : row.segments
    }

    private enum Freshness {
        case fresh(EpisodeSegments?)
        case stale
    }

    private func freshness(of request: EpisodeSegmentRequest, reference: EpisodeSegmentReference) -> Freshness {
        guard !isRetired(request),
              let row = try? table.stored(sourceID: request.sourceID, streamID: request.streamID),
              row.reference == reference,
              IntroDBFreshness.isFresh(kind: row.kind, fetchedAt: row.fetchedAt, now: clock.wall())
        else { return .stale }
        return .fresh(row.segments.isEmpty ? nil : row.segments)
    }

    private static func presentable(_ outcome: IntroDBOutcome) -> EpisodeSegments? {
        guard case .found(let segments, _) = outcome, !segments.isEmpty else { return nil }
        return segments
    }

    /// Räumt beim ersten Zugriff nach dem Start Zeilen, die älter als 365 Tage sind, gedeckelt. Scheitert das,
    /// versucht es der nächste Zugriff erneut.
    private func prepareIfNeeded(_ ticket: Ticket) {
        guard !didPrune else { return }
        let cutoff = clock.wall().addingTimeInterval(-IntroDBGateRules.maxRowAge)
        var pruned = false
        ticket.quiesce.performGuardedWrite(sinceEpoch: ticket.epoch) {
            pruned = (try? table.pruneStale(before: cutoff)) != nil && (try? table.trimToLimit()) != nil
            if modelContext.hasChanges { modelContext.rollback() }
        }
        didPrune = pruned
    }

    // MARK: - Für Tests

    var runningCount: Int { running }
    var waitingCount: Int { waiters.count }
    var rowCount: Int { (try? table.count()) ?? -1 }

    func dayCount() -> Int {
        let today = IntroDBDayCounter.utcDay(of: clock.wall())
        return IntroDBDayCounter.read(defaults: defaults)?.effectiveCount(on: today) ?? 0
    }
}

/// Der Dienst erfüllt den Port der Sitzung (Protokoll liegt in `IPTVModels`).
extension EpisodeSegmentService: EpisodeSegmentProviding {}

/// Ergebnis von `purgeRemovedSources` (B-907 PR 5b): wie viele Quellen geräumt wurden und ob nichts offen blieb.
public struct EpisodeSegmentPurgeResult: Sendable, Equatable {
    public let purged: Int
    /// `false`: Das Inventar war nicht lesbar oder ein Löschen scheiterte — die Räumung ist zu wiederholen.
    public let isComplete: Bool

    public init(purged: Int, isComplete: Bool) {
        self.purged = purged
        self.isComplete = isComplete
    }
}
