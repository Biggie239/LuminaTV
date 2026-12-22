import Foundation
import Observation
import IPTVModels

// MARK: - Nähte (damit Tests Antworten anhalten können)

/// Der Leser der Übersicht (Plan 4.5). `ChannelCacheRepository` ist die einzige Produktivform.
public protocol ContentOverviewReading: Sendable {
    func contentOverview(
        sourceID: UUID, kind: ChannelKind, locks: ContentLockScope, offset: Int, limit: Int
    ) async throws -> ContentOverviewListing
}

extension ChannelCacheRepository: ContentOverviewReading {}

/// Die Schreibseite der Ausblendung. `HiddenGroupRepository` ist die einzige Produktivform.
public protocol ContentOverviewHiddenWriting: Sendable {
    /// Liefert, ob etwas geschrieben wurde. Der Sperrstand wird erst am Schreibbeginn ausgewertet.
    func setHidden(
        _ hidden: Bool, key: HiddenGroupKey, locks: @Sendable () async -> ContentLockScope
    ) async throws -> Bool
    /// `confirmedKeys`: genau die Kategorien, die die Rückfrage genannt hat. Geschrieben wird höchstens
    /// `confirmedKeys ∩ jetzt erlaubte Ziele`; `nil` heißt „alle erlaubten Ziele“ (nur Tests und Aufräumwege).
    func setAllHidden(
        _ hidden: Bool, sourceID: UUID, kind: ChannelKind, confirmedKeys: Set<HiddenGroupKey>?,
        locks: @Sendable () async -> ContentLockScope
    ) async throws -> Int
}

extension HiddenGroupRepository: ContentOverviewHiddenWriting {}

/// Die Sperrseite: Lese-Epoche und Schloss-Schreiben. `ParentalControlModel` ist die einzige
/// Produktivform.
@MainActor
public protocol ContentOverviewLocking: AnyObject, Sendable {
    var lockEpoch: ContentLockEpoch { get }
    var canOfferLocking: Bool { get }
    /// Steigt bei jedem Wieder-Sperren und Abbruch: Eine Meldung aus einer Sitzung gilt nur in ihr.
    var sessionEpoch: Int { get }
    var lockWriteFailure: ParentalLockWriteFailure? { get }
    func closeLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool
    func openLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool
    /// Entfernt die Sperre einer Kategorie, die es im Katalog nicht mehr gibt („Entfernen“ einer veralteten Sperre).
    func removeLock(group key: HiddenGroupKey) async -> Bool
    func dismissLockWriteFailure()
}

extension ContentOverviewLocking {
    /// Doubles ohne Sitzungszähler: eine Sitzung.
    public var sessionEpoch: Int { 0 }
}

// Die Konformanz steht in `ParentalControlModel.swift`: `Sendable` erbt sie vom Protokoll und muss in
// der Datei der Klasse stehen.

// MARK: - Speicher

/// Hält die geladene Übersicht „Inhalt" (B-906, Plan 4.5).
///
/// - **Auftrag** (`Job`) = Quelle, Art, Lese-Epoche, „Import sichtbar", Änderungskennung der
///   Ausblendungen. Die Oberfläche übergibt ihn an `load`.
/// - **Generation** steigt bei jedem neuen Auftrag, jedem Auffrischen, bei `reset()` und beim Start
///   eines Sammel-Laufs. Jeder Rücklauf trägt die Generation seines Starts.
/// - **Ein einziger Schreibtrichter** `commit(_:for:generation:)` setzt Zeilen, Zahlen, Phase und den
///   Stand „geladen für". Er prüft Generation, Auftrag und Lese-Epoche **an der Schreibstelle**.
/// - **Synchron neutral:** Die sichtbaren Zeilen und Zahlen sind nur dann nicht leer, wenn Quelle,
///   Art und die **aktuelle** Lese-Epoche (`permitsData(builtFor:)`) zum geladenen Stand passen. Beim
///   Wieder-Sperren oder einem Katalog-Commit unter greifender Sperre verschwinden gesperrte Zeilen
///   deshalb im selben Durchlauf, vor jedem `await` des Neuladens. Alle Aktionen gelten nur unter
///   derselben Bedingung.
@MainActor
@Observable
public final class ContentOverviewStore { // swiftlint:disable:this type_body_length
    public struct Job: Equatable, Sendable {
        public var sourceID: UUID?
        public var kind: ChannelKind
        public var epoch: ContentLockEpoch
        /// Ein Import oder Quellenwechsel läuft: kein Laden.
        public var importVisible: Bool
        /// Ändert sich, wenn sich die Ausblendungen (iCloud) ändern.
        public var hiddenToken: Int

        public init(
            sourceID: UUID?, kind: ChannelKind, epoch: ContentLockEpoch, importVisible: Bool = false,
            hiddenToken: Int = 0
        ) {
            self.sourceID = sourceID
            self.kind = kind
            self.epoch = epoch
            self.importVisible = importVisible
            self.hiddenToken = hiddenToken
        }

        var isLoadable: Bool { sourceID != nil && !importVisible }
    }

    public enum Phase: Sendable, Equatable { case idle, loading, loaded, failed }

    public enum ActionFailure: Sendable, Equatable {
        case hiddenNotSaved, bulkNotSaved, lockListFull, lockNotSaved

        /// Sperrbezogene Meldungen verraten den Füllstand oder Zustand der Sperrliste und gelten nur in der
        /// Sitzung, aus der sie stammen.
        var isLockRelated: Bool { self == .lockListFull || self == .lockNotSaved }
    }

    /// Was eine Sammelbestätigung trägt (Nutzerentscheid 2026-11-28): Quelle, Art, die Richtung und **genau die
    /// Schlüssel der Kategorien, die die Rückfrage genannt hat** — ihre Zahl ist die Zahl im Dialog. Am Schreibtor
    /// gilt `Schlüssel ∩ jetzt erlaubte Ziele`; was danach ein- oder ausgeblendet wurde, bleibt unberührt.
    public struct BulkConfirmation: Equatable, Sendable {
        public let sourceID: UUID
        public let kind: ChannelKind
        /// `true` = „Alle ausblenden“, `false` = „Alle anzeigen“.
        public let hides: Bool
        public let keys: Set<HiddenGroupKey>
        /// Die Lese-Epoche (Sperrstand und Katalogzähler), unter der die Schlüssel gelesen wurden. Die Seite zeigt den
        /// Dialog nur, solange sie der jetzigen Epoche entspricht; sonst gäbe er Zahlen aus einem anderen Sperrstand.
        public let readEpoch: ContentLockEpoch

        /// Die Zahl im Dialog.
        public var count: Int { keys.count }
    }

    /// **Wohin die Ansicht gerade schaut**: Quelle und Bereich, die sie jetzt zeigt. Die Ansicht
    /// setzt ihren Bereich sofort, meldet den neuen Auftrag aber erst in einem späteren Task; bis dahin hielte der Speicher
    /// den Stand des vorherigen Bereichs. Jede Lesestelle und jede Aktion der Ansicht fragt deshalb mit ihrem Ziel
    /// (`…(for:)`, `expecting:`): ein Stand, der nicht zu diesem Ziel gehört, erscheint nicht und lässt nichts schreiben.
    public struct Target: Equatable, Sendable {
        public let sourceID: UUID?
        public let kind: ChannelKind

        public init(sourceID: UUID?, kind: ChannelKind) {
            self.sourceID = sourceID
            self.kind = kind
        }
    }

    private struct Loaded {
        let job: Job
        var rows: [ContentOverviewRow]
        var totalCount: Int
        var hiddenCount: Int
        var staleLockedGroups: [HiddenGroupKey]
        var isProvisional: Bool
    }

    private enum Change {
        case firstPage(ContentOverviewListing)
        case nextPage(ContentOverviewListing)
        case readFailed
        case cancelled
    }

    private let reader: any ContentOverviewReading
    private let writer: any ContentOverviewHiddenWriting
    private let locking: any ContentOverviewLocking

    private var generation = 0
    /// Identität der Anzeige-Instanz: steigt bei `reset()` und wenn `load` auf eine andere Quelle oder
    /// Art wechselt (A → B → A ergibt drei verschiedene Werte). Meldungen aus Aktionen gelten nur für
    /// die Instanz, in der sie gestartet wurden — ein Wertvergleich des Auftrags genügt dafür nicht.
    private var displayID = 0
    /// Entzogene Schreibfreigabe: gesetzt, sobald eine Folgeseite den gespeicherten Stand als flüchtig
    /// entlarvt; erst eine passende, gespeicherte Erstseite gibt sie wieder frei. Ein Abruffehler ändert
    /// daran nichts (die Daten bleiben sichtbar, Schreiben bleibt aus).
    private var writesRevoked = false
    public private(set) var job: Job?
    private var loaded: Loaded?
    public private(set) var phase: Phase = .idle
    /// Ein Nachladen oder Auffrischen scheiterte; der alte Stand bleibt stehen.
    public private(set) var readFailed = false
    public private(set) var isLoadingMore = false
    public private(set) var isRunningBulk = false
    public private(set) var isWriting = false
    private var storedFailure: ActionFailure?
    /// Sitzungszähler, unter dem eine sperrbezogene Meldung entstand.
    private var failureSession = 0

    /// Die Meldung der letzten Aktion. Eine sperrbezogene gilt nur in ihrer Sitzung: Nach dem Wieder-Sperren
    /// ist sie **sofort** weg und kehrt nach erneuter PIN nicht zurück (andere Sitzungszahl).
    public var actionFailure: ActionFailure? {
        guard let storedFailure else { return nil }
        if storedFailure.isLockRelated, failureSession != locking.sessionEpoch { return nil }
        return storedFailure
    }

    public init(
        reader: any ContentOverviewReading, writer: any ContentOverviewHiddenWriting,
        locking: any ContentOverviewLocking
    ) {
        self.reader = reader
        self.writer = writer
        self.locking = locking
    }

    // MARK: Lesen für die Oberfläche (synchron neutral)

    /// Der geladene Stand, **nur** wenn er zu Auftrag und aktueller Lese-Epoche passt.
    private var current: Loaded? {
        guard let loaded, let job, job.isLoadable, loaded.job.sourceID == job.sourceID,
              loaded.job.kind == job.kind,
              locking.lockEpoch.permitsData(builtFor: loaded.job.epoch)
        else { return nil }
        return loaded
    }

    /// Der geladene Stand, **nur** wenn er zum Ziel der Ansicht gehört (siehe `Target`).
    private func current(for target: Target) -> Loaded? {
        guard let cur = current, cur.job.sourceID == target.sourceID, cur.job.kind == target.kind else { return nil }
        return cur
    }

    /// Ob der gezeigte Stand zum Ziel der Ansicht gehört.
    public func matches(_ target: Target) -> Bool { current(for: target) != nil }
    public func rows(for target: Target) -> [ContentOverviewRow] { current(for: target)?.rows ?? [] }
    public func totalCount(for target: Target) -> Int { current(for: target)?.totalCount ?? 0 }
    public func hiddenCount(for target: Target) -> Int { current(for: target)?.hiddenCount ?? 0 }
    public func staleLockedGroups(for target: Target) -> [HiddenGroupKey] { current(for: target)?.staleLockedGroups ?? [] }
    public func hasMore(for target: Target) -> Bool { current(for: target).map { $0.rows.count < $0.totalCount } ?? false }
    public func isProvisional(for target: Target) -> Bool { current(for: target)?.isProvisional ?? false }
    /// Ob Auge, Sammelknöpfe und Schloss **für dieses Ziel** angeboten werden dürfen.
    public func allowsWriting(for target: Target) -> Bool { matches(target) && allowsWriting }

    public var rows: [ContentOverviewRow] { current?.rows ?? [] }
    public var totalCount: Int { current?.totalCount ?? 0 }
    public var hiddenCount: Int { current?.hiddenCount ?? 0 }
    public var staleLockedGroups: [HiddenGroupKey] { current?.staleLockedGroups ?? [] }
    public var hasMore: Bool { current.map { $0.rows.count < $0.totalCount } ?? false }
    /// Ob Zeilen und Zahlen gerade gezeigt werden dürfen.
    public var isCurrent: Bool { current != nil }
    /// Flüchtige Zeilen („Katalog wird aktualisiert"): sichtbar, aber ohne Schreibfreigabe.
    public var isProvisional: Bool { current?.isProvisional ?? false }
    /// Ob Auge, Sammelknöpfe und Schloss angeboten werden dürfen.
    public var allowsWriting: Bool { writeCriterion != nil }

    /// **Das eine Schreibkriterium** für Anzeige und Aktionen: ein passender, nicht flüchtiger Stand und
    /// keine entzogene Freigabe. Auge, Sammel und beide Schlossrichtungen prüfen genau dieses.
    private var writeCriterion: Loaded? {
        guard let cur = current, !cur.isProvisional, !writesRevoked else { return nil }
        return cur
    }

    public func dismissActionFailure() { storedFailure = nil }

    // MARK: Laden

    public func load(_ newJob: Job) async {
        if newJob == job, phase == .loaded || phase == .loading { return }
        generation += 1
        let gen = generation
        if job?.sourceID != newJob.sourceID || job?.kind != newJob.kind {
            displayID += 1
            writesRevoked = false
        }
        job = newJob
        isLoadingMore = false
        readFailed = false
        guard newJob.isLoadable else {
            loaded = nil
            phase = .idle
            return
        }
        if let existing = loaded, existing.job.sourceID != newJob.sourceID || existing.job.kind != newJob.kind {
            loaded = nil
        }
        phase = current != nil ? .loaded : .loading
        await readFirstPage(for: newJob, generation: gen, limit: ContentOverviewListing.pageSize)
    }

    /// Verwirft alles (Seite verlassen, Quelle weg).
    public func reset() {
        generation += 1
        displayID += 1
        writesRevoked = false
        storedFailure = nil
        job = nil
        loaded = nil
        phase = .idle
        isLoadingMore = false
        readFailed = false
    }

    public func loadMore() async {
        guard let cur = current, cur.job == job, cur.rows.count < cur.totalCount, !isLoadingMore,
              !isRunningBulk, let sourceID = cur.job.sourceID
        else { return }
        let gen = generation
        let job = cur.job
        isLoadingMore = true
        do {
            let listing = try await reader.contentOverview(
                sourceID: sourceID, kind: job.kind, locks: job.epoch.scope, offset: cur.rows.count,
                limit: ContentOverviewListing.pageSize
            )
            if Task.isCancelled {
                commit(.cancelled, for: job, generation: gen)
            } else if !commit(.nextPage(listing), for: job, generation: gen), gen == generation {
                // Der Katalog hat sich zwischen den Seiten geändert: neu aufsetzen statt mischen.
                await refreshCurrent()
            }
        } catch {
            commit(Task.isCancelled || error is CancellationError ? .cancelled : .readFailed, for: job, generation: gen)
        }
    }

    private func readFirstPage(for job: Job, generation gen: Int, limit: Int) async {
        guard let sourceID = job.sourceID else { return }
        do {
            let listing = try await reader.contentOverview(
                sourceID: sourceID, kind: job.kind, locks: job.epoch.scope, offset: 0, limit: limit
            )
            commit(Task.isCancelled ? .cancelled : .firstPage(listing), for: job, generation: gen)
        } catch {
            commit(Task.isCancelled || error is CancellationError ? .cancelled : .readFailed, for: job, generation: gen)
        }
    }

    /// Frischt den **dann aktuellen** Auftrag auf (nach Auge, Schloss, Sammel-Lauf). Der alte Stand
    /// bleibt stehen, bis die neue Antwort passt; ein Fehler lässt ihn stehen.
    ///
    /// `context`: Betrifft das Nachladen ein bestimmtes Schreiben, wird Quelle und Art **hier** geprüft —
    /// ohne Unterbrechung bis zur Eröffnung der Lesung. Ein dazwischen begonnenes `load` für eine andere
    /// Quelle oder Art wird so nie verdrängt.
    private func refreshCurrent(for context: ActionStart? = nil) async {
        guard var fresh = job, fresh.isLoadable else { return }
        if let context, fresh.sourceID != context.sourceID || fresh.kind != context.kind { return }
        generation += 1
        let gen = generation
        isLoadingMore = false
        // Die Lese-Epoche von jetzt, nicht die des Antippens: Ein Schloss ändert die Markierungsliste.
        fresh.epoch = locking.lockEpoch
        job = fresh
        let limit = min(max(ContentOverviewListing.pageSize, loaded?.rows.count ?? 0), ContentOverviewListing.maxWindow)
        await readFirstPage(for: fresh, generation: gen, limit: limit)
    }

    // MARK: Aktionen

    /// Wo eine Aktion gestartet wurde: Anzeige-Instanz plus Quelle und Art, die sie betrifft.
    private struct ActionStart {
        let displayID: Int
        let sourceID: UUID
        let kind: ChannelKind
        /// Sitzungszähler bei Aktionsbeginn: Eine Meldung aus einer ersetzten Sitzung wird verworfen.
        let session: Int
    }

    private func actionStart(_ cur: Loaded) -> ActionStart? {
        guard let sourceID = cur.job.sourceID else { return nil }
        return ActionStart(displayID: displayID, sourceID: sourceID, kind: cur.job.kind, session: locking.sessionEpoch)
    }

    /// Eine Meldung gilt nur für die Anzeige-Instanz, in der die Aktion startete.
    private func report(_ failure: ActionFailure?, for start: ActionStart) {
        guard let failure, displayID == start.displayID else { return }
        if failure.isLockRelated, start.session != locking.sessionEpoch { return }
        storedFailure = failure
        failureSession = start.session
    }

    /// Nachladen nur nach einem **ausgeführten** Schreiben und nur, wenn es den aktuellen Auftrag
    /// (Quelle, Art) betrifft. Fehler und Abbruch laden nie nach und erhöhen keine Generation.
    /// Testnaht: läuft synchron zu Beginn des Nachladens nach einem Schreiben — davor kann ein Test eine
    /// andere Anzeige einreihen, die vor dem unabhängigen Task an die Reihe kommt.
    @ObservationIgnored var testHookBeforeRefreshAfterWrite: (@MainActor () -> Void)?

    private func refreshAfterWrite(_ start: ActionStart) async {
        testHookBeforeRefreshAfterWrite?()
        // Eigener, vom Schreib-Task unabhängiger Task: Wurde der Aufrufer nach dem Speichern abgebrochen,
        // darf das Nachladen dadurch nicht scheitern. Die Prüfung auf Quelle und Art liegt im Task
        // (`refreshCurrent(for:)`), nicht davor: Bis der Task läuft, kann eine andere Anzeige begonnen haben.
        await Task { await self.refreshCurrent(for: start) }.value
    }

    private func sperrstand() -> @Sendable () async -> ContentLockScope {
        let locking = locking
        return { await MainActor.run { locking.lockEpoch.scope } }
    }

    /// Auge. Das Schreiben trägt den vollen Schlüssel und holt seine Freigabe selbst am
    /// Schreibbeginn; die Anzeige ändert erst das Auffrischen.
    public func setHidden(_ hidden: Bool, for row: ContentOverviewRow, expecting target: Target? = nil) async {
        guard let cur = writeCriterion, target.map(matches) ?? true, cur.rows.contains(where: { $0.key == row.key }),
              !isRunningBulk, !isWriting, let start = actionStart(cur)
        else { return }
        isWriting = true
        var changed = false
        var failure: ActionFailure?
        do {
            changed = try await writer.setHidden(hidden, key: row.key, locks: sperrstand())
        } catch {
            if !(error is CancellationError), !Task.isCancelled { failure = .hiddenNotSaved }
        }
        isWriting = false
        report(failure, for: start)
        if changed { await refreshAfterWrite(start) }
    }

    /// Die Rückfrage vor „Alle anzeigen“ / „Alle ausblenden“: liest **alle** Zeilen des jetzt angezeigten Stands (in
    /// Fenstern, im angezeigten Sperrstand) und hält die Schlüssel derer fest, die der Lauf ändern würde
    /// (nicht ausgeblendete bzw. ausgeblendete). Ihre Zahl ist die Zahl der Rückfrage. `nil`, wenn nichts zu tun ist,
    /// nichts geschrieben werden darf, das Lesen scheitert oder die Anzeige währenddessen wechselt.
    public func bulkConfirmation(hides: Bool, expecting target: Target? = nil) async -> BulkConfirmation? {
        guard let cur = writeCriterion, target.map(matches) ?? true, let start = actionStart(cur),
              let sourceID = cur.job.sourceID
        else { return nil }
        let readEpoch = cur.job.epoch
        var keys = Set<HiddenGroupKey>()
        var offset = 0
        do {
            while true {
                let listing = try await reader.contentOverview(
                    sourceID: sourceID, kind: start.kind, locks: readEpoch.scope, offset: offset,
                    limit: ContentOverviewListing.maxWindow
                )
                if listing.isProvisional { return nil }
                keys.formUnion(listing.rows.filter { $0.isHidden != hides }.map(\.key))
                offset += listing.rows.count
                if listing.rows.isEmpty || offset >= listing.totalCount { break }
            }
        } catch {
            return nil
        }
        // Die Anzeige muss dieselbe geblieben sein, sonst gehört der Schlüsselsatz zu einem ersetzten Stand.
        // Ein Lesestand aus einem anderen Sperrstand (wieder gesperrt, Liste oder Katalog geändert) wird verworfen —
        // kein Dialog, nie eine Zahl aus der früheren Sitzung.
        guard !Task.isCancelled, !keys.isEmpty, locking.lockEpoch == readEpoch, let now = writeCriterion,
              let after = actionStart(now), after.displayID == start.displayID, after.sourceID == start.sourceID
        else { return nil }
        return BulkConfirmation(sourceID: start.sourceID, kind: start.kind, hides: hides, keys: keys, readEpoch: readEpoch)
    }

    /// Alle anzeigen/ausblenden ohne Bestätigungsschlüssel (alle jetzt erlaubten Ziele) — nur für Tests.
    func setAllHidden(_ hidden: Bool) async { await runBulk(hidden, confirmedKeys: nil, source: nil, kind: nil) }

    /// „Alle anzeigen“ / „Alle ausblenden“ für genau die bestätigten Kategorien. Ist die Quelle oder der Bereich
    /// inzwischen ein anderer, geschieht **nichts**. Am Schreibtor bildet das Repository
    /// `Schlüssel ∩ jetzt erlaubte Ziele` im jetzigen Sperrstand; nichts außerhalb der Bestätigung wird geschrieben.
    public func setAllHidden(confirmed confirmation: BulkConfirmation) async {
        await runBulk(
            confirmation.hides, confirmedKeys: confirmation.keys, source: confirmation.sourceID, kind: confirmation.kind
        )
    }

    private func runBulk(_ hidden: Bool, confirmedKeys: Set<HiddenGroupKey>?, source: UUID?, kind: ChannelKind?) async {
        guard !isRunningBulk, !isWriting, let cur = writeCriterion, let start = actionStart(cur),
              source.map({ $0 == start.sourceID }) ?? true, kind.map({ $0 == start.kind }) ?? true
        else { return }
        // Keine Generation hier: Ein Lauf ohne Ergebnis (0, Fehler, Abbruch) darf eine laufende, für
        // denselben Anzeigeauftrag gültige Lesung nicht verwerfen. Erst ein bestätigtes Schreiben
        // frischt auf (`refreshAfterWrite`) und erhöht dabei die Generation.
        isRunningBulk = true
        var changed = 0
        var failure: ActionFailure?
        do {
            changed = try await writer.setAllHidden(
                hidden, sourceID: start.sourceID, kind: start.kind, confirmedKeys: confirmedKeys, locks: sperrstand()
            )
        } catch {
            if !(error is CancellationError), !Task.isCancelled { failure = .bulkNotSaved }
        }
        isRunningBulk = false
        report(failure, for: start)
        if changed > 0 { await refreshAfterWrite(start) }
    }

    /// **Entfernen einer veralteten Sperre**: derselbe Schreibweg wie Auge und Schloss — am
    /// Schreibbeginn, ohne Unterbrechung bis zum Modellaufruf, müssen Ziel (Quelle, Bereich), Schreibfreigabe und der noch
    /// gültige Eintrag stimmen; ein Fehler gilt nur in seiner Sitzung. Ein alter Knopf-Callback nach einem Wechsel
    /// schreibt nichts.
    public func removeStaleLock(_ key: HiddenGroupKey, expecting target: Target? = nil) async {
        guard let cur = writeCriterion, target.map(matches) ?? true, cur.staleLockedGroups.contains(key),
              locking.canOfferLocking, !isRunningBulk, !isWriting, let start = actionStart(cur)
        else { return }
        isWriting = true
        let removed = await locking.removeLock(group: key)
        isWriting = false
        if !removed { report(.lockNotSaved, for: start) }
        locking.dismissLockWriteFailure()
        if removed { await refreshAfterWrite(start) }
    }

    /// Schloss schließen. Läuft einzeln; die Prüfung am Schreiben liegt im Modell.
    public func closeLock(_ row: ContentOverviewRow, expecting target: Target? = nil) async {
        await runLock(row, expecting: target) { await $0.closeLock(group: row.key, isRecognized: row.isRecognized) }
    }

    /// Schloss öffnen (bei erkannter Kategorie zugleich freigeben).
    public func openLock(_ row: ContentOverviewRow, expecting target: Target? = nil) async {
        await runLock(row, expecting: target) { await $0.openLock(group: row.key, isRecognized: row.isRecognized) }
    }

    private func runLock(
        _ row: ContentOverviewRow, expecting target: Target?, _ write: (any ContentOverviewLocking) async -> Bool
    ) async {
        guard let cur = writeCriterion, target.map(matches) ?? true, cur.rows.contains(where: { $0.key == row.key }),
              locking.canOfferLocking, !isRunningBulk, !isWriting, let start = actionStart(cur)
        else { return }
        isWriting = true
        let saved = await write(locking)
        isWriting = false
        if !saved {
            report(locking.lockWriteFailure == .listFull ? .lockListFull : .lockNotSaved, for: start)
        }
        locking.dismissLockWriteFailure()
        if saved { await refreshAfterWrite(start) }
    }
}

// MARK: - Der einzige Schreibtrichter

extension ContentOverviewStore {
    /// Setzt Zeilen, Zahlen, Phase und den Stand „geladen für" — und nur hier. Liefert, ob die
    /// Änderung übernommen wurde.
    @discardableResult
    private func commit(_ change: Change, for job: Job, generation gen: Int) -> Bool {
        guard gen == generation, job == self.job else { return false }
        switch change {
        case .firstPage(let listing):
            return commitFirstPage(listing, for: job)
        case .nextPage(let listing):
            return commitNextPage(listing, for: job)
        case .readFailed:
            isLoadingMore = false
            if current != nil { readFailed = true } else { phase = .failed }
            return true
        case .cancelled:
            isLoadingMore = false
            if phase == .loading { phase = loaded == nil ? .idle : .loaded }
            return true
        }
    }

    private func commitFirstPage(_ listing: ContentOverviewListing, for job: Job) -> Bool {
        guard locking.lockEpoch.permitsData(builtFor: job.epoch) else { return false }
        loaded = Loaded(
            job: job, rows: listing.rows, totalCount: listing.totalCount, hiddenCount: listing.hiddenCount,
            staleLockedGroups: listing.staleLockedGroups, isProvisional: listing.isProvisional
        )
        phase = .loaded
        readFailed = false
        // Eine passende, gespeicherte Erstseite gibt die Schreibfreigabe wieder frei.
        if !listing.isProvisional { writesRevoked = false }
        return true
    }

    private func commitNextPage(_ listing: ContentOverviewListing, for job: Job) -> Bool {
        isLoadingMore = false
        guard locking.lockEpoch.permitsData(builtFor: job.epoch), var existing = loaded, existing.job == job
        else { return false }
        // Die Schreibfreigabe gehört zum ganzen angezeigten Stand: bei abweichender Bereitschaft keine
        // Seiten verbinden; `loadMore` setzt über den Erstseitenpfad neu auf. Gespeichert → flüchtig
        // entzieht die Freigabe im selben Zustandsübergang, nicht erst nach der neuen Erstseite.
        if listing.isProvisional != existing.isProvisional {
            if listing.isProvisional { writesRevoked = true }
            return false
        }
        guard listing.offset == existing.rows.count, listing.totalCount == existing.totalCount else { return false }
        existing.rows += listing.rows
        loaded = existing
        return true
    }
}
