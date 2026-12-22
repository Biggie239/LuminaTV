import Foundation

/// Asynchrone Zielsuche für Live-Zappen (B-562).
///
/// Hält drei getrennte Dinge: das **bestätigte** Fenster des laufenden Senders, ein **vorläufiges**
/// Fenster mit Bedienzeiger auf dem zuletzt angeforderten echten Sender und eine FIFO-Warteschlange
/// noch nicht vollständig berechneter Befehle. Rohseiten und Sichtbarkeit kommen als
/// `@Sendable`-Funktionen herein — die Session kennt weder SwiftData noch Katalog-Snapshots.
///
/// Neue Eingaben brechen ein laufendes Seiten-Nachladen nicht ab. Erst ein angenommenes
/// `commit` macht das vorläufige Fenster zum bestätigten; ein angenommenes `reject` rollt den
/// Zeiger auf den bestätigten Sender zurück.
public actor LiveZapNavigationSession<Element: Sendable & Equatable> {
    public typealias Direction = LiveZapWindow<Element>.Direction
    public typealias PageLoader = @Sendable (_ offset: Int, _ limit: Int) async throws -> [Element]
    public typealias Visibility = @Sendable (Element) -> Bool

    public enum Settlement: Sendable, Equatable {
        case accepted(committedWindow: LiveZapWindow<Element>)
        case rejected
        case cancelled

        /// Das bestätigte Fenster gehört zur Annahme selbst. Dadurch muss die App nach dem
        /// Commit keinen zweiten Aktor-Hop einfügen, bevor sie den Engine-Load startet.
        public var committedWindow: LiveZapWindow<Element>? {
            guard case .accepted(let committedWindow) = self else { return nil }
            return committedWindow
        }
    }

    private enum QueuedKind {
        case neighbor(Direction)
        case absolute(Int)
    }

    private struct QueuedCommand {
        let serial: Int
        let kind: QueuedKind
        let requestID: UUID?
    }

    private struct FoundTarget {
        let element: Element
        let index: Int
        let window: LiveZapWindow<Element>
    }

    private let pageSize: Int
    private let isVisible: Visibility
    private let loadPage: PageLoader

    private var confirmedWindow: LiveZapWindow<Element>
    private var provisionalWindow: LiveZapWindow<Element>
    private var generation = 0
    private var nextSerial = 0
    private var queue: [QueuedCommand] = []
    private var inFlight: QueuedCommand?
    private var isProcessing = false
    private var latestSelection: Selection?
    private var lastOutcomeAfterSerial: (serial: Int, outcome: NavigationOutcome)?
    private var settlementSignals: [CheckedContinuation<Void, Never>] = []
    private var isCancelled = false
    /// Abbruch-Grenze: Jeder Befehl mit `serial <= cancelBarrierSerial` gilt dauerhaft als
    /// abgebrochen — auch der gerade rechnende. Ein einzelnes Bool reichte nicht, weil die nächste
    /// Eingabe es zurückgesetzt und damit das Ergebnis des abgebrochenen Befehls wiederbelebt hätte.
    private var cancelBarrierSerial = 0
    private let outcomeContinuation: AsyncStream<NavigationOutcome>.Continuation

    nonisolated public let outcomes: AsyncStream<NavigationOutcome>

    public init(
        window: LiveZapWindow<Element>,
        pageSize: Int,
        isVisible: @escaping Visibility,
        loadPage: @escaping PageLoader
    ) {
        self.confirmedWindow = window
        self.provisionalWindow = window
        self.pageSize = max(pageSize, 1)
        self.isVisible = isVisible
        self.loadPage = loadPage
        let (stream, continuation) = AsyncStream.makeStream(
            of: NavigationOutcome.self,
            bufferingPolicy: .unbounded
        )
        self.outcomes = stream
        self.outcomeContinuation = continuation
    }

    public var committedWindow: LiveZapWindow<Element> { confirmedWindow }
    public var pendingWindow: LiveZapWindow<Element> { provisionalWindow }
    @discardableResult
    public func enqueueNeighbor(_ direction: Direction) -> Int? {
        guard !isCancelled else { return nil }
        nextSerial += 1
        queue.append(QueuedCommand(serial: nextSerial, kind: .neighbor(direction), requestID: nil))
        kickProcessor()
        return nextSerial
    }

    @discardableResult
    public func enqueueAbsolute(rawIndex: Int, requestID: UUID? = nil) -> Int? {
        guard !isCancelled else { return nil }
        nextSerial += 1
        queue.append(QueuedCommand(serial: nextSerial, kind: .absolute(rawIndex), requestID: requestID))
        kickProcessor()
        return nextSerial
    }

    public func commit(_ selection: Selection) async -> Settlement {
        await settle(selection, isCommit: true)
    }

    public func reject(_ selection: Selection) async -> Settlement {
        await settle(selection, isCommit: false)
    }

    /// Bricht ausstehende absolute Auswahl und wartende Commit-/Reject-Antworten still ab.
    /// Ein später eintreffendes Seiten- oder Resolve-Ergebnis ändert danach weder Sender noch Fenster.
    ///
    /// Der Bedienzeiger fällt auf den bestätigten Sender zurück: Die vorläufige Position gehört zu
    /// einer Auswahl, die nie mehr bestätigt werden kann — der nächste Wisch muss vom laufenden
    /// Sender aus rechnen.
    ///
    /// Rückgabe: Zahl der Befehle, die deshalb **kein** Ergebnis mehr melden (Warteschlange plus
    /// der gerade rechnende). Der Aufrufer rechnet damit genau diese Anfragen selbst ab.
    @discardableResult
    public func cancelPending() -> Int {
        let discarded = queue.count + (inFlight == nil ? 0 : 1)
        generation += 1
        queue.removeAll()
        latestSelection = nil
        cancelBarrierSerial = nextSerial
        provisionalWindow = confirmedWindow
        signalSettlements()
        return discarded
    }

    /// Beendet die Session vollständig — Aufrufer ist der Player-Lifecycle.
    public func finish() {
        isCancelled = true
        cancelPending()
        outcomeContinuation.finish()
    }

    // MARK: - Settlement

    private func settle(_ selection: Selection, isCommit: Bool) async -> Settlement {
        if isCancelledCommand(selection) { return .cancelled }
        while hasUnsettledCommands(after: selection.commandSerial) {
            await withCheckedContinuation { continuation in
                settlementSignals.append(continuation)
            }
            if isCancelledCommand(selection) { return .cancelled }
        }
        return applySettlement(selection, isCommit: isCommit)
    }

    private func isCancelledCommand(_ selection: Selection) -> Bool {
        isCancelled || selection.commandSerial <= cancelBarrierSerial
    }

    private func hasUnsettledCommands(after serial: Int) -> Bool {
        if let inFlight, inFlight.serial > serial { return true }
        return queue.contains { $0.serial > serial }
    }

    private func applySettlement(_ selection: Selection, isCommit: Bool) -> Settlement {
        if isCancelledCommand(selection) { return .cancelled }
        if let latest = latestSelection, latest.generation > selection.generation {
            return .rejected
        }
        if case .returnToCommitted? = lastOutcomeAfterSerial?.outcome,
           let last = lastOutcomeAfterSerial, last.serial > selection.commandSerial {
            return .rejected
        }
        guard latestSelection?.generation == selection.generation else {
            return .rejected
        }
        if isCommit {
            confirmedWindow = selection.window
            provisionalWindow = selection.window
        } else {
            generation += 1
            provisionalWindow = confirmedWindow
            latestSelection = nil
        }
        return .accepted(committedWindow: confirmedWindow)
    }

    private func signalSettlements() {
        let signals = settlementSignals
        settlementSignals.removeAll()
        for signal in signals {
            signal.resume()
        }
    }

    // MARK: - Queue

    private func kickProcessor() {
        guard !isProcessing else { return }
        isProcessing = true
        Task { await processQueue() }
    }

    private func processQueue() async {
        while let command = queue.first {
            queue.removeFirst()
            inFlight = command
            let outcome = await compute(command)
            inFlight = nil
            if isCancelled { break }
            // Der Befehl wurde während seiner Berechnung abgebrochen: Ergebnis verwerfen, weder
            // Fenster fortschreiben noch melden.
            if command.serial <= cancelBarrierSerial {
                signalSettlements()
                continue
            }
            apply(outcome, for: command)
            outcomeContinuation.yield(outcome)
            signalSettlements()
        }
        inFlight = nil
        isProcessing = false
        signalSettlements()
    }

    private func apply(_ outcome: NavigationOutcome, for command: QueuedCommand) {
        lastOutcomeAfterSerial = (command.serial, outcome)
        switch outcome {
        case .newSelection(let selection):
            provisionalWindow = selection.window
            latestSelection = selection
        case .returnToCommitted:
            generation += 1
            provisionalWindow = confirmedWindow
            latestSelection = nil
        case .noMovement:
            break
        }
    }

    private func compute(_ command: QueuedCommand) async -> NavigationOutcome {
        switch command.kind {
        case .neighbor(let direction):
            return await computeNeighbor(
                direction, serial: command.serial, requestID: command.requestID
            )
        case .absolute(let rawIndex):
            return await computeAbsolute(
                rawIndex, serial: command.serial, requestID: command.requestID
            )
        }
    }
}

private extension LiveZapNavigationSession {
    func computeNeighbor(
        _ direction: Direction, serial: Int, requestID: UUID?
    ) async -> NavigationOutcome {
        do {
            guard let found = try await findVisibleNeighbor(
                from: provisionalWindow, direction: direction
            ) else {
                return .noMovement(commandSerial: serial, requestID: requestID)
            }
            if found.index == confirmedWindow.currentIndex {
                return .returnToCommitted(commandSerial: serial, requestID: requestID)
            }
            generation += 1
            return .newSelection(
                Selection(
                    generation: generation,
                    commandSerial: serial,
                    requestID: requestID,
                    element: found.element,
                    rawIndex: found.index,
                    window: found.window
                )
            )
        } catch {
            return .noMovement(commandSerial: serial, requestID: requestID)
        }
    }

    private func computeAbsolute(
        _ rawIndex: Int, serial: Int, requestID: UUID?
    ) async -> NavigationOutcome {
        do {
            guard rawIndex >= 0, rawIndex < provisionalWindow.totalCount else {
                return .noMovement(commandSerial: serial, requestID: requestID)
            }
            if rawIndex == confirmedWindow.currentIndex {
                return provisionalWindow.currentIndex == confirmedWindow.currentIndex
                    ? .noMovement(commandSerial: serial, requestID: requestID)
                    : .returnToCommitted(commandSerial: serial, requestID: requestID)
            }
            guard let found = try await loadCentered(on: rawIndex) else {
                return .noMovement(commandSerial: serial, requestID: requestID)
            }
            guard isVisible(found.element) else {
                return .noMovement(commandSerial: serial, requestID: requestID)
            }
            generation += 1
            return .newSelection(
                Selection(
                    generation: generation,
                    commandSerial: serial,
                    requestID: requestID,
                    element: found.element,
                    rawIndex: found.index,
                    window: found.window
                )
            )
        } catch {
            return .noMovement(commandSerial: serial, requestID: requestID)
        }
    }

    private func findVisibleNeighbor(
        from start: LiveZapWindow<Element>,
        direction: Direction
    ) async throws -> FoundTarget? {
        var window = start
        var index = start.currentIndex
        while true {
            switch direction {
            case .previous: index -= 1
            case .next: index += 1
            }
            guard index >= 0, index < window.totalCount else { return nil }
            window = try await ensureLoaded(window, containing: index, direction: direction)
            guard window.contains(absoluteIndex: index) else { return nil }
            let element = window.elements[index - window.offset]
            if isVisible(element) {
                let focused = LiveZapWindow(
                    elements: window.elements,
                    offset: window.offset,
                    totalCount: window.totalCount,
                    currentIndex: index,
                    cap: window.cap
                )
                return FoundTarget(element: element, index: index, window: focused)
            }
        }
    }

    func ensureLoaded(
        _ window: LiveZapWindow<Element>,
        containing index: Int,
        direction: Direction
    ) async throws -> LiveZapWindow<Element> {
        var window = window
        while !window.contains(absoluteIndex: index) {
            let pageOffset: Int
            let limit: Int
            switch direction {
            case .previous:
                guard window.offset > 0 else { return window }
                pageOffset = max(0, window.offset - pageSize)
                limit = window.offset - pageOffset
            case .next:
                pageOffset = window.offset + window.elements.count
                guard pageOffset < window.totalCount else { return window }
                limit = min(pageSize, window.totalCount - pageOffset)
            }
            guard limit > 0 else { return window }
            let page = try await loadPage(pageOffset, limit)
            guard !page.isEmpty else { return window }
            let merged = window.merging(page: page, at: pageOffset)
            if merged == window { return window }
            window = merged
        }
        return window
    }

    private func loadCentered(on index: Int) async throws -> FoundTarget? {
        let total = provisionalWindow.totalCount
        let cap = provisionalWindow.cap
        let radius = max(cap / 2, 1)
        let lower = max(0, index - radius)
        let upper = min(total, index + radius + 1)
        guard upper > lower else { return nil }
        let page = try await loadPage(lower, upper - lower)
        guard !page.isEmpty else { return nil }
        let window = LiveZapWindow(
            elements: page,
            offset: lower,
            totalCount: total,
            currentIndex: index,
            cap: cap
        )
        guard window.contains(absoluteIndex: index) else { return nil }
        return FoundTarget(element: page[index - lower], index: index, window: window)
    }
}
