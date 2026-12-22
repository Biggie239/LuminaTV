import Foundation
import IPTVModels

/// Der zentral ausgelieferte TMDB-Schlüssel samt Abdruck (B-902).
///
/// Der Abdruck reist **mit dem Schlüssel**: Zwischen Absenden und
/// Ablehnung kann der Schlüsselbund schon einen neuen tragen; verworfen wird nur, wenn der Abdruck
/// noch passt. Einen Schlüssel des Nutzers gibt es nicht (F3).
///
/// **Der Schlüssel erscheint nirgends als Text** — `print`, Interpolation, `dump` und Testfehler
/// nennen nur den Abdruck.
public struct ResolvedTMDBKey: Sendable {
    public let apiKey: String
    public let fingerprint: String

    public init(apiKey: String, fingerprint: String) {
        self.apiKey = apiKey
        self.fingerprint = fingerprint
    }
}

extension ResolvedTMDBKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ResolvedTMDBKey(<verdeckt>, fingerprint: \(fingerprint))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["fingerprint": fingerprint], displayStyle: .struct) }
}

/// Wer auf einen zurückgewiesenen Schlüssel reagiert — mit dem **Abdruck**, nie mit dem Schlüssel.
/// Im Betrieb (ab PR 3) verwirft der Abholweg ihn nur, wenn der Abdruck noch passt, und holt neu.
public typealias TMDBKeyRejectionReport = @Sendable (_ fingerprint: String) async -> Void

/// Schlüssel, Transport, Ablehnungsmeldung und gemeinsamer Deckel — **der eine Weg zu TMDB**
/// (B-902). **Nicht verdrahtet** bis PR 4a.
///
/// Jeder Aufruf geht durch `perform`: Dort wird ein 401 gemeldet (einmal, an einer Stelle, für
/// jeden Endpunkt) und der gemeinsame Deckel (`TMDBRequestGate`) eingehalten. Eine eigene
/// Eine Freigabe oder ein Opt-in gibt es nicht: TMDB ist ab Werk an.
public struct TMDBAccess: Sendable {
    let key: ResolvedTMDBKey
    let transport: TMDBTransport
    let reportRejection: TMDBKeyRejectionReport?
    let gate: TMDBRequestGate
    let language: MetadataContentLanguage

    public init(
        key: ResolvedTMDBKey,
        transport: TMDBTransport = .live,
        reportRejection: TMDBKeyRejectionReport? = nil,
        gate: TMDBRequestGate = .shared,
        language: MetadataContentLanguage = .current
    ) {
        self.key = key
        self.transport = transport
        self.reportRejection = reportRejection
        self.gate = gate
        self.language = language
    }

    /// Derselbe Zugang über einen anderen Transport (Messung, B-711-Muster).
    func withTransport(_ transport: TMDBTransport) -> TMDBAccess {
        TMDBAccess(key: key, transport: transport, reportRejection: reportRejection, gate: gate, language: language)
    }

    /// Derselbe Zugang in einer anderen Inhaltssprache (englischer Zweitabruf der Folgentexte).
    func withLanguage(_ language: MetadataContentLanguage) -> TMDBAccess {
        TMDBAccess(key: key, transport: transport, reportRejection: reportRejection, gate: gate, language: language)
    }

    func perform<Value: Sendable>(_ operation: @Sendable (TMDBClient) async throws -> Value) async throws -> Value {
        try await gate.enter()
        do {
            let value = try await operation(TMDBClient(apiKey: key.apiKey, transport: transport, language: language))
            await gate.leave()
            return value
        } catch TMDBError.unauthorized {
            await gate.leave()
            await reportRejection?(key.fingerprint)
            throw TMDBError.unauthorized
        } catch TMDBError.throttled(let retryAfter) {
            await gate.leaveThrottled(retryAfter: retryAfter)
            throw TMDBError.throttled(retryAfter: retryAfter)
        } catch {
            await gate.leave()
            throw error
        }
    }
}

/// Gemeinsamer Deckel aller TMDB-Anfragen eines Prozesses (Plan 10.3): höchstens
/// `maxConcurrent` gleichzeitig und ein Mindestabstand zwischen zwei Starts. Ein 429 hält alle
/// weiteren Starts für die vom Server genannte Wartezeit an (ohne Angabe: `defaultThrottlePause`).
///
/// Die Werte liegen bewusst weit unter der von TMDB genannten Grenze (rund 50 Anfragen je Sekunde
/// und 20 Verbindungen je Adresse): Der teuerste Fall ist das Raster-Scrollen (F4), und ein Gerät
/// soll nie in die Drosselung laufen.
public actor TMDBRequestGate {
    public static let shared = TMDBRequestGate()

    /// **Vortritt für das, was gerade auf dem Schirm entsteht** (B-972): Wartet eine solche Anfrage, startet vor ihr keine
    /// gewöhnliche. Deckel, Mindestabstand und Drosselpause gelten unverändert; es ändert sich nur die Reihenfolge. Beim
    /// Kaltstart standen sonst rund zwanzig Suchen der Reihen vor der ersten Folie der Start-Bühne (etwa 1 s).
    @TaskLocal public static var hasPrecedence = false

    let maxConcurrent: Int
    let minimumSpacing: Duration
    let defaultThrottlePause: Duration
    private let clock = ContinuousClock()
    private var inFlight = 0
    private var waitingWithPrecedence = 0
    private var nextStart: ContinuousClock.Instant
    private var pausedUntil: ContinuousClock.Instant

    public init(
        maxConcurrent: Int = 6,
        minimumSpacing: Duration = .milliseconds(50),
        defaultThrottlePause: Duration = .seconds(10)
    ) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.minimumSpacing = minimumSpacing
        self.defaultThrottlePause = defaultThrottlePause
        let now = ContinuousClock().now
        nextStart = now
        pausedUntil = now
    }

    /// Wartet, bis ein Start erlaubt ist. Ein Abbruch während des Wartens wirft `CancellationError`
    /// und belegt keinen Platz.
    func enter() async throws {
        let precedes = Self.hasPrecedence
        if precedes { waitingWithPrecedence += 1 }
        defer { if precedes { waitingWithPrecedence -= 1 } }
        while true {
            try Task.checkCancellation()
            let now = clock.now
            if inFlight < maxConcurrent, now >= nextStart, now >= pausedUntil, precedes || waitingWithPrecedence == 0 {
                inFlight += 1
                nextStart = now.advanced(by: minimumSpacing)
                return
            }
            let target = max(nextStart, pausedUntil)
            // Voll belegt oder eine andere hat Vortritt, aber zeitlich frei: kurz warten.
            let wait = target > now ? now.duration(to: target) : .milliseconds(20)
            try await clock.sleep(for: max(wait, .milliseconds(5)))
        }
    }

    func leave() {
        inFlight = max(0, inFlight - 1)
    }

    /// Wie `leave`, und alle weiteren Starts warten die Drosselpause ab.
    func leaveThrottled(retryAfter: TimeInterval?) {
        inFlight = max(0, inFlight - 1)
        let pause = retryAfter.map { Duration.milliseconds(Int64(min(max(0, $0), 3600) * 1000)) }
            ?? defaultThrottlePause
        pausedUntil = max(pausedUntil, clock.now.advanced(by: pause))
    }

    /// Für Tests: wie viele Anfragen gerade laufen.
    var runningCount: Int { inFlight }
}
