import Foundation
import IPTVModels
import IPTVSync
import SwiftData
@testable import IPTVMetadata

/// Erfundene Referenzen — keine echten Serien.
enum IntroDBTestRefs {
    static let a = EpisodeSegmentReference(imdbID: "tt0123456", season: 2, episode: 3)!
    static let b = EpisodeSegmentReference(imdbID: "tt0123456", season: 2, episode: 4)!
    static let c = EpisodeSegmentReference(imdbID: "tt7654321", season: 1, episode: 1)!
}

/// Von Hand nachgebaute Antworten nach dem Messprotokoll vom 2026-11-25 (Form: `null` oder Objekt je Abschnitt).
enum IntroDBFixtures {
    static func segment(start: Int, end: Int, count: Int = 2) -> String {
        """
        {"start_sec":\(start),"end_sec":\(end),"start_ms":\(start * 1000),"end_ms":\(end * 1000),
         "confidence":1,"submission_count":\(count),"updated_at":"2026-01-01T00:00:00Z"}
        """
    }

    /// Intro 12–58 s, Rückblick 0–10 s, Abspann 2400–2700 s.
    static let full = """
    {"imdb_id":"tt0123456","season":2,"episode":3,
     "intro":\(segment(start: 12, end: 58)),"recap":\(segment(start: 0, end: 10, count: 1)),
     "outro":\(segment(start: 2400, end: 2700, count: 3)),"post_credits":null,
     "no_intro":false,"no_recap":false,"no_outro":false}
    """

    static let introOnly = """
    {"intro":\(segment(start: 20, end: 80)),"recap":null,"outro":null,"post_credits":null,
     "no_intro":false,"no_recap":true,"no_outro":false}
    """

    /// Nicht erfasst oder nicht vorhanden: alles `null`.
    static let allNull = """
    {"intro":null,"recap":null,"outro":null,"post_credits":null,
     "no_intro":false,"no_recap":false,"no_outro":false}
    """

    static let allNullWithFlags = """
    {"intro":null,"recap":null,"outro":null,"post_credits":null,
     "no_intro":true,"no_recap":true,"no_outro":false}
    """

    static let invalidQuery = #"{"error":"Invalid query params."}"#

    static func ok(_ json: String) -> IntroDBTransport.Response {
        IntroDBTransport.Response(statusCode: 200, data: Data(json.utf8))
    }
}

/// Zeichnet jede gesendete Anfrage auf und antwortet über ein Skript. Misst die Gleichzeitigkeit und kann an
/// einem Latch hängen.
final class IntroDBScriptedTransport: @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) async throws -> IntroDBTransport.Response

    private let lock = NSLock()
    private var seen: [URLRequest] = []
    private var inFlight = 0
    private var peak = 0
    private var replyValue: Reply
    private var latchValue: MDBListTestLatch?
    private var beforeGateValue: (@Sendable () -> Void)?
    private var onStartValue: (@Sendable () -> Void)?

    init(_ reply: @escaping Reply = { _ in IntroDBFixtures.ok(IntroDBFixtures.full) }) { replyValue = reply }

    convenience init(status: Int, json: String = "{}", retryAfter: TimeInterval? = nil) {
        self.init { _ in IntroDBTransport.Response(statusCode: status, data: Data(json.utf8), retryAfter: retryAfter) }
    }

    func setReply(_ reply: @escaping Reply) { lock.withLock { replyValue = reply } }
    func setLatch(_ latch: MDBListTestLatch?) { lock.withLock { latchValue = latch } }
    /// Läuft in `prepare`, also vor dem Start — der letzte Moment vor dem Netz.
    var beforeGate: (@Sendable () -> Void)? {
        get { lock.withLock { beforeGateValue } }
        set { lock.withLock { beforeGateValue = newValue } }
    }

    /// Läuft **im** `start` des Transports, also unter Widerrufs- und Fenstersperre — ein Test kann hier einen
    /// Transportstart festhalten (synchron blockieren) und von einem anderen Thread aus schließen lassen.
    /// Der Haken zählt nicht als Start; gezählt wird erst danach. Er darf das Fenster nie selbst anfassen.
    var onStart: (@Sendable () -> Void)? {
        get { lock.withLock { onStartValue } }
        set { lock.withLock { onStartValue = newValue } }
    }

    var requests: [URLRequest] { lock.withLock { seen } }
    var calls: Int { requests.count }
    var peakInFlight: Int { lock.withLock { peak } }

    var transport: IntroDBTransport {
        IntroDBTransport { [self] request in
            // Zweiphasig wie der echte Transport: `prepare` sendet nichts, gezählt wird erst in `start`.
            beforeGate?()
            let started = IntroDBTestFlag(false)
            let picked = Picked()
            return IntroDBTransport.Call(
                start: { [self] in
                    onStart?()
                    started.value = true
                    picked.set(lock.withLock { () -> (Reply, MDBListTestLatch?) in
                        seen.append(request)
                        inFlight += 1
                        peak = max(peak, inFlight)
                        return (replyValue, latchValue)
                    })
                },
                response: { [self] in
                    // Vertragsverletzung: `response` ohne vorheriges `start`.
                    guard started.value, let (reply, latch) = picked.get() else { throw URLError(.unknown) }
                    do {
                        try await latch?.wait()
                        let response = try await reply(request)
                        lock.withLock { inFlight -= 1 }
                        return response
                    } catch {
                        lock.withLock { inFlight -= 1 }
                        throw error
                    }
                }
            )
        }
    }

    /// Hält Antwortskript und Latch, die `start` bestimmt hat.
    private final class Picked: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (Reply, MDBListTestLatch?)?
        func set(_ new: (Reply, MDBListTestLatch?)) { lock.withLock { value = new } }
        func get() -> (Reply, MDBListTestLatch?)? { lock.withLock { value } }
    }

    func client() -> IntroDBClient {
        IntroDBClient(transport: transport)
    }
}

/// Ein Wahrheitswert, den ein Test zur Laufzeit umlegen kann (Schalter, Netzstatus, Quelle bekannt).
final class IntroDBTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ value: Bool) { storage = value }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

/// Ein einstellbarer Haken, der im Commit des Dienstes vor dem Save läuft (Phasenwechsel zwischen Vorbereitung und Commit).
final class IntroDBTestHook: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?

    func set(_ new: (@Sendable () -> Void)?) { lock.withLock { action = new } }
    func run() { lock.withLock { action }?() }
}

/// Der einfache Konformer für Tests, die das Fenster nicht selbst prüfen: Es gilt, was die Flags sagen. `perform`
/// prüft die Flags erneut und führt `body` ohne eigene Sperre aus (die Flags tragen ihre).
final class IntroDBFlagClearance: EpisodeSegmentClearing, @unchecked Sendable {
    private let online: IntroDBTestFlag
    private let sourceKnown: IntroDBTestFlag

    init(online: IntroDBTestFlag, sourceKnown: IntroDBTestFlag) {
        self.online = online
        self.sourceKnown = sourceKnown
    }

    func isOpen(_ need: EpisodeSegmentNeed, sourceID: UUID) -> Bool {
        sourceKnown.value && (need == .local || online.value)
    }

    func perform(_ need: EpisodeSegmentNeed, sourceID: UUID, _ body: () -> Void) -> Bool {
        guard isOpen(need, sourceID: sourceID) else { return false }
        body()
        return true
    }
}

/// Eine Freigabe, die beim `closeAt`-ten Durchlauf ihrer Gültigkeitsprüfung einen Schließer ausführt — der Wechsel
/// „nach der Vorprüfung, vor dem Fenster“. Die Prüfung läuft **innerhalb** von `performIfValid`, also nach den
/// Abkürzungen und `stage`, aber vor der Fenstersperre. `fired` belegt, dass der Auslöser wirklich feuerte.
/// Durchläufe je `segments(for:)`: 1 = Bindung (`enter`), 2 = Transportstart, 3 = Speichern der Antwort,
/// 4 = Ausgabe.
final class IntroDBClosingPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var didFire = false
    private let closeAt: Int?
    private let closer: @Sendable () -> Void

    /// `closeAt == nil`: Kontrollfall ohne Schließer.
    init(closeAt: Int?, closer: @escaping @Sendable () -> Void) {
        self.closeAt = closeAt
        self.closer = closer
    }

    var fired: Bool { lock.withLock { didFire } }

    var permit: EpisodeSegmentFetchPermit {
        EpisodeSegmentFetchPermit(isValid: { [self] in
            let call = lock.withLock { () -> Int in
                calls += 1
                return calls
            }
            if call == closeAt {
                closer()
                lock.withLock { didFire = true }
            }
            return true
        })
    }
}

/// Hält einen Abschnitt synchron fest: Der Haken meldet `arrived` und wartet auf `release()`. Läuft auf einem
/// Thread der Aufgabe, die den Abschnitt hält; der Test selbst blockiert nie.
final class IntroDBHeldSection: @unchecked Sendable {
    private let arrivedSignal = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var entries = 0
    private let holdOnEntry: Int

    /// Hält beim `holdOnEntry`-ten Betreten (ab 1); frühere und spätere laufen durch.
    init(holdOnEntry: Int = 1) { self.holdOnEntry = holdOnEntry }

    /// Der Haken (vom Dienst gerufen).
    func enter() {
        let entry = lock.withLock { () -> Int in
            entries += 1
            return entries
        }
        guard entry == holdOnEntry else { return }
        arrivedSignal.signal()
        releaseSignal.wait()
    }

    /// Wartet (gedeckelt, ohne den Test zu blockieren), bis der Abschnitt festgehalten wird.
    func waitUntilArrived() async -> Bool {
        let arrivedSignal = arrivedSignal
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: arrivedSignal.wait(timeout: .now() + 20) == .success)
            }
        }
    }

    func release() { releaseSignal.signal() }
}

/// Alles, was ein Test des Dienstes braucht: eigene Defaults, Uhr, Transport, Container, Schalter.
final class EpisodeSegmentBed: @unchecked Sendable {
    let suite = "EpisodeSegmentServiceTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let clock = MDBListTestClock()
    let transport: IntroDBScriptedTransport
    let container: ModelContainer
    let enabled = IntroDBTestFlag(true)
    let online = IntroDBTestFlag(true)
    let sourceKnown = IntroDBTestFlag(true)
    /// `true`: Jeder Save im Commit des Dienstes scheitert.
    let saveFails = IntroDBTestFlag(false)
    /// Läuft im Commit vor dem Save (nach der Vorbereitung); kein Wurf.
    let beforeSaveHook = IntroDBTestHook()
    /// `true`: Das Lesen des Tabellen-Inventars in `purgeRemovedSources` scheitert.
    let inventoryFails = IntroDBTestFlag(false)
    let permits = EpisodeSegmentPermitSource()
    let service: EpisodeSegmentService
    let source = UUID()
    /// Das **echte** Freigabefenster (offen für `source`), wenn der Test es verlangt; sonst `nil`, und der Dienst
    /// bekommt einen einfachen Flag-Konformer über `online` und `sourceKnown`.
    let clearance: EpisodeSegmentClearance?

    init(
        reply: @escaping IntroDBScriptedTransport.Reply = { _ in IntroDBFixtures.ok(IntroDBFixtures.full) },
        realClearance: Bool = false
    ) throws {
        defaults = UserDefaults(suiteName: suite) ?? .standard
        transport = IntroDBScriptedTransport(reply)
        container = try ModelContainerFactory.makeInMemoryContainer()
        let real = realClearance ? EpisodeSegmentClearance() : nil
        clearance = real
        real?.noteOnline(true)
        real?.enterForeground(confirmedSources: [source])
        service = Parts(
            container: container, defaults: defaults, transport: transport, clock: clock,
            enabled: enabled, online: online, sourceKnown: sourceKnown, saveFails: saveFails,
            inventoryFails: inventoryFails, beforeSaveHook: beforeSaveHook, clearance: real
        ).makeService()
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    /// Die Teile, aus denen ein Dienst besteht — gemeinsam für den ersten und jeden „neu gestarteten“.
    private struct Parts {
        let container: ModelContainer
        let defaults: UserDefaults
        let transport: IntroDBScriptedTransport
        let clock: MDBListTestClock
        let enabled: IntroDBTestFlag
        let online: IntroDBTestFlag
        let sourceKnown: IntroDBTestFlag
        let saveFails: IntroDBTestFlag
        let inventoryFails: IntroDBTestFlag
        let beforeSaveHook: IntroDBTestHook
        let clearance: EpisodeSegmentClearance?

        func makeService() -> EpisodeSegmentService {
            let (enabled, online, sourceKnown, saveFails) = (enabled, online, sourceKnown, saveFails)
            let (inventoryFails, beforeSaveHook) = (inventoryFails, beforeSaveHook)
            // `UserDefaults` ist dokumentiert threadsicher, aber nicht als `Sendable` markiert.
            nonisolated(unsafe) let defaults = defaults
            let gate: any EpisodeSegmentClearing = clearance ?? IntroDBFlagClearance(online: online, sourceKnown: sourceKnown)
            return EpisodeSegmentService(
                modelContainer: container, defaults: defaults, transport: transport.transport,
                clock: clock.clock, isEnabled: { enabled.value }, clearance: gate,
                beforeSave: {
                    beforeSaveHook.run()
                    if saveFails.value { throw URLError(.cannotWriteToFile) }
                },
                beforeInventory: { if inventoryFails.value { throw URLError(.cannotOpenFile) } }
            )
        }
    }

    /// Ein „Neustart“: ein zweiter Dienst über denselben Defaults und Container.
    func restartedService() -> EpisodeSegmentService {
        Parts(
            container: container, defaults: defaults, transport: transport, clock: clock,
            enabled: enabled, online: online, sourceKnown: sourceKnown, saveFails: saveFails,
            inventoryFails: inventoryFails, beforeSaveHook: beforeSaveHook, clearance: clearance
        ).makeService()
    }

    func request(
        _ stream: String = "ep-1", reference: EpisodeSegmentReference? = IntroDBTestRefs.a
    ) -> EpisodeSegmentRequest {
        EpisodeSegmentRequest(sourceID: source, streamID: stream, reference: reference)
    }

    func segments(
        _ request: EpisodeSegmentRequest, service: EpisodeSegmentService? = nil,
        permit: EpisodeSegmentFetchPermit? = nil
    ) async -> EpisodeSegments? {
        await (service ?? self.service).segments(for: request, permit: permit ?? permits.permit()).unsealed
    }

    /// Gespeicherte Marken ohne Netz, ausgepackt über `apply`.
    func stored(
        _ request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit? = nil
    ) async -> EpisodeSegments? {
        await service.stored(for: request, permit: permit ?? permits.permit()).unsealed
    }

    // MARK: Beobachten (über einen eigenen Kontext, nie über den des Dienstes)

    func rows() throws -> [CachedEpisodeSegments] {
        try ModelContext(container).fetch(FetchDescriptor<CachedEpisodeSegments>(sortBy: [SortDescriptor(\.streamID)]))
    }

    func rowCount() throws -> Int { try rows().count }
    var dayCounter: IntroDBDayCounter? { IntroDBDayCounter.read(defaults: defaults) }
    var serverPause: IntroDBServerPause? { IntroDBServerPause.read(defaults: defaults) }

    /// Legt eine Zeile direkt an (Ausgangslage), ohne den Dienst.
    func seed(
        stream: String = "ep-1", reference: EpisodeSegmentReference = IntroDBTestRefs.a,
        kind: EpisodeSegmentsResultKind = .found, age: TimeInterval = 3_600, trusted: Bool = true
    ) throws {
        let context = ModelContext(container)
        let row = CachedEpisodeSegments(
            sourceID: source, streamID: stream, imdbID: reference.imdbID, season: reference.numbering.season,
            episode: reference.numbering.episode, resultKind: kind, boundFromTrustedContext: trusted,
            fetchedAt: clock.now.addingTimeInterval(-age)
        )
        if kind == .found { row.setSegments(IntroDBTestBed.seededSegments) }
        context.insert(row)
        try context.save()
    }
}

enum IntroDBTestBed {
    static let seededSegments = EpisodeSegments(
        intro: SkipSegment(kind: .intro, start: 5, end: 65), introSubmissionCount: 4
    )
}

extension IntroDBClient {
    /// Test-Hilfe: vorbereiten, starten, auf das Ergebnis warten — ohne Dienst und ohne Schranke.
    func segments(for reference: EpisodeSegmentReference) async throws -> IntroDBOutcome {
        let prepared = try prepare(for: reference)
        prepared.start()
        return try await prepared.outcome()
    }
}

extension EpisodeSegmentDelivery {
    /// Packt die Marken über `apply` aus — nur, solange Freigabe und Reset-Epoche noch gelten.
    var unsealed: EpisodeSegments? {
        var taken: EpisodeSegments?
        apply { taken = $0 }
        return taken
    }
}
