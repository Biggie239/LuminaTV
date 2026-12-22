import CoreGraphics
import Foundation
import os

public enum PosterImagePrefetchResult: Equatable, Sendable {
    /// **Mit der Herkunft der Bytes** (B-723): Nur so kann die Messsonde einen Plattentreffer von
    /// einem Netzabruf unterscheiden. Als Nutzlast am vorhandenen Fall statt als zweiter Fall
    /// daneben — sonst müsste jede künftige Auswertung an das Geschwister denken, und genau diese
    /// Klasse Fehler hat dieses Projekt schon mehrfach bezahlt.
    case loaded(fromDisk: Bool)
    /// **Mit der Art des Fehlschlags** (B-753): Ein Aufrufer, der daraufhin eine
    /// Ersatzadresse waehlt, muss „diese Adresse taugt nicht" von „gerade ging es nicht" trennen
    /// koennen. Ohne diese Unterscheidung wuerde ein einziger Netzaussetzer ein funktionierendes
    /// Anbieter-Bild fuer den Rest der Sitzung verdraengen.
    case terminalFailure(PosterFailureKind)
    case cancelled
}

/// Warum ein Bildabruf endgueltig gescheitert ist (B-753).
///
/// Die Grenze verlaeuft entlang der Frage, ob die **Gegenstelle geantwortet hat**:
///
/// - `.definitive` — es kamen Bytes an, die kein brauchbares Bild ergeben. Das ist der typische
///   Fall einer Anbieter-Adresse, die ins Leere zeigt: Der Server liefert eine Fehlerseite, und
///   die dekodiert nicht. Auch eine beschaedigte Datei faellt hierunter. Ein erneuter Versuch
///   liefert dasselbe Ergebnis, solange der Anbieter nichts aendert.
/// - `.transient` — es kamen gar keine Bytes an: Frist abgelaufen, offline, Verbindung abgerissen.
///   Darueber, ob die Adresse taugt, sagt das **nichts**.
///
/// **Die Statusnummer wird bewusst nicht ausgewertet.** Der Byte-Weg prueft sie heute an keiner
/// Stelle; ein 404 kommt hier als nicht dekodierbare Fehlerseite an und ist damit ohnehin
/// `.definitive`. Eine zweite Wahrheit ueber denselben Sachverhalt einzuziehen waere teurer als
/// der Gewinn.
public enum PosterFailureKind: Equatable, Sendable {
    case definitive
    case transient
}

private actor PosterByteLoadGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// Alleiniger Zustand: Wer in `waiters` steht, wartet noch. Genau ein Pfad nimmt ihn heraus
    /// und weckt ihn — `release` regulär, `cancelWaiter` werfend. Ein zusätzliches Abbruch-Merkmal
    /// gibt es bewusst nicht; es müsste von drei Pfaden verbraucht werden und ist dreimal leck
    /// gelaufen. Der Abbruch-Fall vor dem Einreihen hängt stattdessen an `Task.isCancelled`.
    private var availableSlots: Int
    private var waiters: [Waiter] = []

    init(limit: Int) { availableSlots = max(1, limit) }

    func acquire() async throws {
        try Task.checkCancellation()
        if availableSlots > 0 {
            availableSlots -= 1
            return
        }
        try await waitForSlot()
    }

    private func waitForSlot() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await enqueue(id)
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// `Task.isCancelled` genügt hier: Das Flag steht, bevor `onCancel` läuft, und dieser
    /// Continuation-Body ist ein synchroner Actor-Abschnitt — ein Abbruch dazwischen erreicht
    /// `cancelWaiter` erst danach und findet den Kellner dann in der Schlange.
    private func enqueue(_ id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            guard !Task.isCancelled else {
                continuation.resume(throwing: CancellationError())
                return
            }
            waiters.append(Waiter(id: id, continuation: continuation))
        }
    }

    /// Ein abgebrochener Kellner darf den Platz erben: Sein Abruf prüft direkt nach `acquire`
    /// auf Abbruch und gibt ihn über denselben Weg zurück.
    func release() {
        guard !waiters.isEmpty else {
            availableSlots += 1
            return
        }
        waiters.removeFirst().continuation.resume()
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/// Kellner je Flug, ohne MainActor — `onCancel` muss den letzten Abbruch sofort sehen.
private struct FlightWaiterTable: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [UUID: Set<UUID>]())

    func add(_ waiterID: UUID, to flightID: UUID) {
        lock.withLock { state in
            var ids = state[flightID] ?? []
            ids.insert(waiterID)
            state[flightID] = ids
        }
    }

    /// `true`, wenn dieser Kellner der letzte war.
    func remove(_ waiterID: UUID, from flightID: UUID) -> Bool {
        lock.withLock { state in
            guard var ids = state[flightID], ids.remove(waiterID) != nil else {
                return false
            }
            if ids.isEmpty {
                state[flightID] = nil
                return true
            }
            state[flightID] = ids
            return false
        }
    }

    func remaining(for flightID: UUID) -> Int {
        lock.withLock { $0[flightID]?.count ?? 0 }
    }
}

/// Gemeinsamer Pixel-Ladeweg für sichtbare Karten und das Vorwärmen beim Quellenwechsel.
/// Der Typ liegt auf dem MainActor, weil auch der synchrone `PosterImageCache` dort lebt.
@MainActor
public final class PosterImagePreheater {
    public static let shared = PosterImagePreheater()

    typealias ByteLoader = @Sendable (URL) async throws -> Data

    /// Intern statt dateiprivat, weil der Plattenweg in `+Disk` denselben Schlüssel liest.
    struct RequestKey: Hashable, Sendable {
        let url: URL
        let requiredPixelSize: Int
        /// B-823: Zielfläche in Gerätepixeln für formatfüllende Bilder, sonst `nil`. Gehört in den
        /// Schlüssel, weil dieselbe Adresse mit anderer Fläche eine andere Decode-Kante ergibt.
        var fillPixels: CGSize?
    }

    private struct ByteFlight {
        let id: UUID
        let task: Task<Data, any Error>
    }

    private let byteLoader: ByteLoader
    /// Der Plattenspeicher (B-723). `nil` heißt: nur Arbeitsspeicher und Netz — die Vorgabe im
    /// Paket-Test, damit die bestehenden Zusagen dieses Typs ohne Platte prüfbar bleiben.
    /// Gelesen wird er ausschließlich über `networkBackedDiskStore(for:)` in `+Disk`.
    let diskStore: PosterDiskStore?
    private let failureLifetime: Duration
    private let byteLoadTimeout: Duration
    private let byteLoadGate: PosterByteLoadGate
    let clock = ContinuousClock()
    private var byteFlights: [URL: ByteFlight] = [:]
    /// Adresse → wann der Merker ablaeuft UND warum er gesetzt wurde. Die Art gehoert dazu, seit
    /// der Aufrufer daraus eine Ersatzentscheidung ableitet (B-753): Ein aus dem Merker
    /// beantworteter zweiter Versuch muss dieselbe Art melden wie der erste.
    var failedUntil: [URL: (expiry: ContinuousClock.Instant, kind: PosterFailureKind)] = [:]
    private let flightWaiters = FlightWaiterTable()
    /// Wartende am laufenden Abruf einer Adresse — nur für Tests (zwei Wartende
    /// müssen nachweislich am selben Abruf hängen, bevor einer geht).
    func waiterCount(for url: URL) -> Int {
        byteFlights[url].map { flightWaiters.remaining(for: $0.id) } ?? 0
    }
    /// B-882: Sitzungs-Merkliste der Quellabmessungen je Adresse (auch „zu klein"). Nur Zustand;
    /// die Logik steht in `+SourceSize`.
    var knownSourceSizes: [URL: CGSize] = [:]
    /// B-898 R3b: Adressen, die `warmDisk` in dieser Sitzung als auf der Platte liegend gemeldet hat. Nur
    /// Zustand; die Logik steht in `+DiskWarm`.
    var warmedOnDisk: Set<URL> = []
    static let warmedOnDiskCapacity = 2_000
    #if DEBUG
    /// Nur Tests: ersetzt die Probedekodierung von `warmDisk` (Abbruch mitten in der Probe). Im
    /// Release-Build gibt es die Überschreibung nicht.
    var warmProbe: (@Sendable (Data) async -> Bool)?
    #endif

    /// Gesamtdauer eines Byte-Abrufs. Tröpfelnde Antworten zählen mit; das Vollbild
    /// ist nicht abbrechbar, Bilder sind nicht essenziell.
    public static let defaultByteLoadTimeout: Duration = .seconds(8)

    public convenience init() {
        self.init(
            failureLifetime: .seconds(30),
            byteLoadTimeout: Self.defaultByteLoadTimeout,
            byteLoader: Self.loadBytes,
            diskStore: PosterDiskStore.shared
        )
    }

    init(
        failureLifetime: Duration = .seconds(30),
        byteLoadTimeout: Duration = .seconds(8),
        byteLoadLimit: Int = 6,
        byteLoader: @escaping ByteLoader,
        diskStore: PosterDiskStore? = nil
    ) {
        self.failureLifetime = failureLifetime
        self.byteLoadTimeout = byteLoadTimeout
        self.byteLoader = byteLoader
        self.diskStore = diskStore
        byteLoadGate = PosterByteLoadGate(limit: byteLoadLimit)
    }

    /// `fillsTarget` bestellt dasselbe wie `CachedPosterImage(fillsTarget: true)`: Beide Achsen der
    /// Zielfläche müssen die Gerätepixel erreichen (B-823). Ohne es reichte der vorgewärmte Eintrag
    /// einer formatfüllenden Karte nicht, und sie dekodierte beim Zeichnen erneut.
    public func prefetch(
        url: URL,
        targetSize: CGSize,
        displayScale: CGFloat,
        fillsTarget: Bool = false
    ) async -> PosterImagePrefetchResult {
        await prefetch(
            url: url,
            requiredPixelSize: posterImageRequestPixelSize(
                targetSize: targetSize,
                displayScale: displayScale
            ),
            fillPixels: fillsTarget
                ? CGSize(width: targetSize.width * displayScale, height: targetSize.height * displayScale)
                : nil
        )
    }

    func prefetch(
        url: URL,
        requiredPixelSize: Int,
        fillPixels: CGSize? = nil
    ) async -> PosterImagePrefetchResult {
        let key = RequestKey(
            url: url, requiredPixelSize: max(1, requiredPixelSize), fillPixels: fillPixels
        )
        if PosterImageCache.shared.hasImage(for: key) {
            return .loaded(fromDisk: false)
        }

        let now = clock.now
        if let remembered = failedUntil[url], now < remembered.expiry {
            return .terminalFailure(remembered.kind)
        }
        failedUntil[url] = nil

        do {
            // **Die Platte wird hier gelesen — vor dem Flug, dem Tor und der Frist** (B-723).
            //
            // Ein Treffer darf keinen der sechs Torplätze belegen und nicht an der
            // Acht-Sekunden-Frist hängen: Beides gilt dem Netz, und eine Datei, die schon auf dem
            // Gerät liegt, hinter einer Netzdrossel anzustellen machte aus dem Beschleuniger eine
            // zweite Bremse.
            //
            // **Und bewusst NACH `failedUntil`:** Der Merker weist wiederholte Fehlschläge beim
            // Scrollen ohne einen einzigen Wartepunkt ab; die Platte davor zu befragen bürdete
            // jeder gemerkten Fehl-Adresse einen Aktor-Wechsel je Kartenaufbau auf. Eine gute
            // Datei bei gleichzeitig gesetztem Merker ist ohnehin unerreichbar — läge sie dort,
            // hätte es den Netzabruf, der den Merker setzte, nie gegeben.
            if let fromDisk = await loadFromDisk(key) { return fromDisk }
            let data = try await bytes(for: url)
            try Task.checkCancellation()
            let decoded = await Task.detached(priority: .utility) {
                decodePosterImage(
                    data: data, maxPixelSize: key.requiredPixelSize, fillPixels: key.fillPixels
                )
            }.value
            try Task.checkCancellation()
            guard let decoded else {
                // Bytes kamen an und taugen nicht — die Adresse selbst ist das Problem.
                return remember(url, kind: .definitive)
            }
            PosterImageCache.shared.store(
                decoded.cgImage,
                for: key.url,
                requestedPixelSize: key.requiredPixelSize,
                sourcePixelSize: decoded.sourcePixelSize
            )
            // **Abgelegt wird erst NACH erfolgreichem Dekodieren** (B-723). Damit enthält die
            // Platte strukturell nie Bytes, die wir selbst schon als unbrauchbar kennen — der
            // Rückfall unten muss nur noch Schäden von außen abfangen.
            await networkBackedDiskStore(for: url)?.store(data, for: url)
            return .loaded(fromDisk: false)
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            // Es kamen keine Bytes an (Frist, offline, Verbindungsabbruch). Ueber die Adresse
            // sagt das nichts.
            return remember(url, kind: .transient)
        }
    }

    func remember(_ url: URL, kind: PosterFailureKind) -> PosterImagePrefetchResult {
        failedUntil[url] = (clock.now.advanced(by: failureLifetime), kind)
        return .terminalFailure(kind)
    }

    public func clearRememberedFailures() {
        failedUntil.removeAll()
    }

    /// Koalesziert den Byte-Abruf über die Adresse. Der Flug lebt nur, solange jemand wartet —
    /// sonst belegt ein abgebrochener Scroll-Abruf den Sechser-Platz bis zum Timeout. Ein gerade
    /// abgebrochener Flug bleibt kurz eingetragen, weil `onCancel` erst nachgelagert aufräumt; wer
    /// sich darin anhängt, startet frisch statt einen fremden Abbruch zu erben. Das terminiert:
    /// Jeder Durchlauf trägt einen toten Flug aus, ein eigener stirbt nur mit seinen Kellnern.
    func bytes(for url: URL) async throws -> Data {
        while true {
            try Task.checkCancellation()
            let flight = byteFlights[url] ?? startFlight(for: url)
            do {
                return try await finishFlight(flight, url: url)
            } catch is CancellationError {
                guard !Task.isCancelled else { throw CancellationError() }
                if byteFlights[url]?.id == flight.id { byteFlights[url] = nil }
            }
        }
    }

    private func startFlight(for url: URL) -> ByteFlight {
        let id = UUID()
        let byteLoader = byteLoader
        let byteLoadGate = byteLoadGate
        let byteLoadTimeout = byteLoadTimeout
        let task = Task<Data, any Error>(name: "Poster \(url.lastPathComponent)") {
            try await byteLoadGate.acquire()
            do {
                try Task.checkCancellation()
                let data = try await Self.loadBytes(
                    for: url, timeout: byteLoadTimeout, loader: byteLoader
                )
                await byteLoadGate.release()
                return data
            } catch {
                await byteLoadGate.release()
                throw error
            }
        }
        let flight = ByteFlight(id: id, task: task)
        byteFlights[url] = flight
        return flight
    }

    private func finishFlight(_ flight: ByteFlight, url: URL) async throws -> Data {
        let waiterID = UUID()
        let waiters = flightWaiters
        waiters.add(waiterID, to: flight.id)
        return try await withTaskCancellationHandler {
            do {
                let data = try await flight.task.value
                concludeWaiter(waiterID, flight: flight, url: url)
                try Task.checkCancellation()
                return data
            } catch {
                concludeWaiter(waiterID, flight: flight, url: url)
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            if waiters.remove(waiterID, from: flight.id) {
                flight.task.cancel()
            }
            Task { @MainActor in
                self.clearFlightIfAbandoned(url: url, flightID: flight.id)
            }
        }
    }

    private func concludeWaiter(_ waiterID: UUID, flight: ByteFlight, url: URL) {
        if flightWaiters.remove(waiterID, from: flight.id) {
            flight.task.cancel()
        }
        clearFlightIfAbandoned(url: url, flightID: flight.id)
    }

    private func clearFlightIfAbandoned(url: URL, flightID: UUID) {
        guard byteFlights[url]?.id == flightID else { return }
        if flightWaiters.remaining(for: flightID) == 0 {
            byteFlights[url]?.task.cancel()
            byteFlights[url] = nil
        }
    }

    nonisolated private static func loadBytes(
        for url: URL,
        timeout: Duration,
        loader: @escaping ByteLoader
    ) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await loader(url) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PosterByteLoadTimeout()
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else {
                throw PosterByteLoadTimeout()
            }
            return data
        }
    }

    nonisolated private static func loadBytes(for url: URL) async throws -> Data {
        guard url.isFileURL else {
            return try await URLSession.shared.data(from: url).0
        }
        return try await Task.detached(priority: .utility) {
            try Data(contentsOf: url)
        }.value
    }
}

private struct PosterByteLoadTimeout: Error {}
