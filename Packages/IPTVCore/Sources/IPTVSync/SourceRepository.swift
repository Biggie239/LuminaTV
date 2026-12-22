import Foundation
import SwiftData
import IPTVModels

/// **Meldet den lokalen Löschweg einer Quelle** (B-907 PR 5b): Wer von einer Quelle abhängt
/// (der Abschnitts-Dienst mit seinem Freigabefenster), schließt sie **vor** dem Löschen, statt die Löschung erst
/// nach ihrem Commit zu beobachten. `willDelete` kommt, sobald die Zeilen im Tor gelesen sind und bevor die erste
/// Kindzeile verschwindet; `didEnd` kommt immer danach, mit dem Ausgang. Der Rückruf läuft auf dem Actor des
/// Repositories, ist kurz und synchron und ruft nie zurück in den Trichter.
public struct SourceDeletionObserver: Sendable {
    public enum Event: Sendable, Equatable {
        case willDelete(UUID)
        case didEnd(UUID, succeeded: Bool)
    }

    private let handler: @Sendable (Event) -> Void

    public init(_ handler: @escaping @Sendable (Event) -> Void) {
        self.handler = handler
    }

    /// Ohne Beobachter.
    public static let none = SourceDeletionObserver { _ in }

    public func notify(_ event: Event) { handler(event) }
}

/// Sendable-Schnappschuss eines `Source`-Datensatzes — für Reads über die Aktor-Grenze
/// (die `@Model`-Instanz selbst ist nicht `Sendable` und darf den Aktor nicht verlassen).
/// `Hashable` (B-425): wert-getriebene Navigations-Ziele (`navigationDestination(item:)`)
/// tragen den Snapshot direkt im Ziel-Wert — alle Felder sind trivial hashbar.
public struct SourceSnapshot: Sendable, Equatable, Hashable {
    public let id: UUID
    public let kind: SourceKind
    public let displayName: String
    public let credentialRef: UUID?
    public let createdAt: Date
    /// Spiegelt `Source.lastRefreshedAt` — HISTORISCH/UNGENUTZT seit B-409, siehe dortiger
    /// Doku-Kommentar. Die Anzeige liest stattdessen `ChannelCacheRepository.lastRefreshed(
    /// sourceID:)` (geräte-lokal).
    public let lastRefreshedAt: Date?
    /// Spiegelt `Source.epgOverrideSetAt` — nur die Tatsache, nie die Adresse.
    public let epgOverrideSetAt: Date?
    /// Atomare, synchronisierte Entdecken-Auswahl je Art; Auswertung in
    /// `SyncedDiscoverGroupSelectionPayload`.
    public let discoverVODSelectionData: Data?
    public let discoverSeriesSelectionData: Data?

    /// Öffentlicher Memberwise-Init — der implizite ist nur `internal` und reicht nicht für
    /// Aufrufer außerhalb des Moduls (z.B. UI-Code, der einen `Source`-`@Query`-Treffer für
    /// `SourceImporter.import(_:)` in einen Snapshot umwandelt, ohne über den Aktor zu gehen).
    public init(
        id: UUID,
        kind: SourceKind,
        displayName: String,
        credentialRef: UUID?,
        createdAt: Date,
        lastRefreshedAt: Date? = nil,
        epgOverrideSetAt: Date? = nil,
        discoverVODSelectionData: Data? = nil,
        discoverSeriesSelectionData: Data? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.credentialRef = credentialRef
        self.createdAt = createdAt
        self.lastRefreshedAt = lastRefreshedAt
        self.epgOverrideSetAt = epgOverrideSetAt
        self.discoverVODSelectionData = discoverVODSelectionData
        self.discoverSeriesSelectionData = discoverSeriesSelectionData
    }

    /// Kopier-Konvenienz für UI-Code: `@Model`-Instanzen sind nicht `Sendable` (ADR 0002) — ein
    /// `Source`-`@Query`-Treffer muss vor dem Aktor-/Modul-Übertritt (Resolver, Importer, …) auf
    /// diesen Sendable-Schnappschuss kopiert werden. Der Aufrufer bleibt für den Model-Kontext
    /// verantwortlich (Views lesen `source` weiterhin auf dem MainActor, wie bisher) — dieser
    /// Init ersetzt nur die bisher pro View duplizierte Feld-für-Feld-Kopie (B-210).
    public init(copying source: Source) {
        self.init(
            id: source.id,
            kind: source.kind,
            displayName: source.displayName,
            credentialRef: source.credentialRef,
            createdAt: source.createdAt,
            lastRefreshedAt: source.lastRefreshedAt,
            epgOverrideSetAt: source.epgOverrideSetAt,
            discoverVODSelectionData: source.discoverVODSelectionData,
            discoverSeriesSelectionData: source.discoverSeriesSelectionData
        )
    }
}

/// Abstrahiert das Anlegen einer `Source` — injizierbar in `AddSourceService`, damit
/// Fehlerpfade (Rollback verwaister Credentials) mit Test-Fakes prüfbar sind.
public protocol SourceCreating: Sendable {
    func add(kind: SourceKind, displayName: String, credentialRef: UUID?) async throws -> UUID
}

/// Schreib-fokussiertes Repository für `Source`. Aktor-isoliert per `@ModelActor` —
/// liefert ausschließlich Sendable-Werte (keine @Model-Instanzen) über die Aktor-Grenze.
/// UI liest `Source` später direkt via `@Query` auf dem Main-Context.
@ModelActor
public actor SourceRepository: SourceCreating {
    /// Öffentlicher Konstruktor für Clients außerhalb des Moduls: der von `@ModelActor`
    /// synthetisierte `init(modelContainer:)` ist nur modul-intern sichtbar.
    public static func make(modelContainer: ModelContainer) -> SourceRepository {
        SourceRepository(modelContainer: modelContainer)
    }

    @discardableResult
    public func add(
        kind: SourceKind,
        displayName: String,
        credentialRef: UUID? = nil
    ) throws -> UUID {
        if let existingID = try existingDuplicateID(
            kind: kind, displayName: displayName, credentialRef: credentialRef
        ) {
            return existingID
        }

        let source = Source(kind: kind, displayName: displayName, credentialRef: credentialRef)
        modelContext.insert(source)
        try modelContext.saveUnlessResetting()
        return source.id
    }

    public func count() throws -> Int {
        try modelContext.fetchCount(FetchDescriptor<Source>())
    }

    /// Liefert einen Sendable-Schnappschuss der `Source` mit der gegebenen ID, falls vorhanden.
    public func source(id: UUID) throws -> SourceSnapshot? {
        let descriptor = FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })
        guard let source = try modelContext.fetch(descriptor).first else { return nil }
        return SourceSnapshot(copying: source)
    }

    /// **Die maßgebliche Zeile einer ID** (Plan 9b, Zeile 20): Gesyncte Duplikate derselben ID sind
    /// möglich (Architekturregel 5). Maßgeblich ist wie in `PairingInventory.authoritativeRefs` die
    /// erste Zeile **mit** `credentialRef` in der Reihenfolge der Oberfläche (`createdAt`); gibt es keine,
    /// die erste Zeile überhaupt. Deterministisch über `createdAt`, dann die Referenz.
    func authoritativeSource(id: UUID) throws -> SourceSnapshot? {
        let descriptor = FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == id }, sortBy: [SortDescriptor(\Source.createdAt)]
        )
        authoritativeReads += 1
        if let limit = failingAuthoritativeReadsAfter, authoritativeReads > limit { throw InjectedStoreFailure() }
        let rows = try modelContext.fetch(descriptor)
        guard let row = Self.authoritativeRow(in: rows) else { return nil }
        return SourceSnapshot(copying: row)
    }

    /// Die maßgebliche Zeile aus bereits geladenen Zeilen (siehe `authoritativeSource`).
    static func authoritativeRow(in rows: [Source]) -> Source? {
        let withRef = rows.filter { $0.credentialRef != nil }
            .sorted { ($0.createdAt, $0.credentialRef?.uuidString ?? "") < ($1.createdAt, $1.credentialRef?.uuidString ?? "") }
        return withRef.first ?? rows.min { $0.createdAt < $1.createdAt }
    }

    /// Ob eine **andere** Quelle (andere ID) dieselbe Referenz trägt (Plan 9b, Zeile 21).
    func isReferenced(_ credentialRef: UUID, byOtherThan id: UUID) throws -> Bool {
        let descriptor = FetchDescriptor<Source>(
            predicate: #Predicate { $0.credentialRef == credentialRef && $0.id != id }
        )
        return try modelContext.fetchCount(descriptor) > 0
    }

    /// Seitengröße für die objektweise Räumung ALLER Kindzeilen einer Quelle — Ausblende-Regeln,
    /// Favoriten und Weiterschauen-Fortschritte gleichermaßen (B-731). Der Spiegel exportiert
    /// `delete(model:where:)` nicht — deshalb nie den ganzen Bestand auf einmal holen (Regel 7).
    static let sourceChildDeletionPageSize = 64

    /// **Unter dem Nutzerdaten-Tor** (B-731): Ohne es könnte ein Favoriten-Tipp oder ein
    /// Fortschritts-Tick genau zwischen die Räumung seiner Tabelle und die Löschung der Quelle
    /// fallen. Die entstandene Zeile wäre von Geburt an verwaist — und Altbestände räumt nach
    /// dem Nutzerentscheid vom 2026-08-18 bewusst niemand mehr auf. Mit dem Tor gibt es kein
    /// Dazwischen: Der Schreiber läuft ganz davor (seine Zeilen nimmt die Löschung mit) oder ganz
    /// danach (dann findet er keine Quelle mehr, siehe `requireSourceExists`).
    ///
    /// **Nur noch über den Trichter** (B-906 PR A, Plan 9b): `internal`, damit der Compiler jeden Weg
    /// zu `SourceMutationFunnel` zwingt. Die Freigabe `proceed` wird im Tor nach dem Warten **vor** der
    /// Zeilenprüfung gefragt (verbindlicher Beginn) und schreibt danach ohne Suspension.
    ///
    /// Ausgang: `removed(credentialRefs:)` mit allen **im Tor gelesenen** Referenzen der Zeilen, `alreadyMissing`
    /// oder `refused(rowPresent:)` (nichts verändert). Speicherfehler werfen.
    @discardableResult
    func delete(
        id: UUID, proceed: SourceWriteProceed? = nil, observer: SourceDeletionObserver = .none
    ) async throws -> SourceRowDeletion {
        try await SourceWriteGate.withExclusiveAccess(sourceID: id, on: .syncedUserData) {
            let descriptor = FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })
            if let proceed, await !proceed() {
                return .refused(rowPresent: try modelContext.fetch(descriptor).first != nil)
            }
            try failIfInjected(.delete)
            // Gesyncte Duplikate derselben ID (Architekturregel 5, Zeile 23): ALLE Zeilen gehen weg.
            let rows = try modelContext.fetch(descriptor)
            guard !rows.isEmpty else { return .alreadyMissing }
            let credentialRefs = Set(rows.compactMap(\.credentialRef)).sorted { $0.uuidString < $1.uuidString }
            // K1: Wer von der Quelle abhängt, schließt sie vor dem ersten Löschschritt — und erfährt den Ausgang.
            observer.notify(.willDelete(id))
            var succeeded = false
            defer { observer.notify(.didEnd(id, succeeded: succeeded)) }
            // B-426/B-729: Ausblende-Regeln gehören zur Quelle, und ihre Räumung muss den CloudKit-
            // Spiegel erreichen. Reihenfolge und Paginierung liegen zusammen in `SyncedSourceDeletion`
            // — dort sind sie gegen einen scheiternden `save()` festgenagelt.
            for source in rows {
                try SyncedSourceDeletion.delete(
                    source,
                    in: modelContext,
                    pageSize: Self.sourceChildDeletionPageSize,
                    save: { try modelContext.saveUnlessResetting() }
                )
            }
            succeeded = true
            return .removed(credentialRefs: credentialRefs)
        }
    }

    /// Schreibt Anzeigename (`nil`: unverändert) und (optional) den wertfreien B-733-Marker in **einem** Speichervorgang
    /// (löst `rename` und `updateDetails` ab, Plan 9b). `epgOverrideExpected == nil` rührt den Marker
    /// nie an (tvOS: Secrets synchronisieren nie, Nutzerentscheid 2026-08-21); `true` setzt den
    /// Zeitstempel nur bei einem echten Wechsel nil → gesetzt, `false` räumt ihn.
    ///
    /// Ist die Zeile weg, meldet die Funktion `.missing` — nie Erfolg. Mit `proceed` wird die Freigabe
    /// unmittelbar vor der Mutation gefragt (kein Suspensionspunkt dazwischen); verweigert wirft
    /// `ParentalSensitiveRefusal`.
    @discardableResult
    func applyEdit(
        id: UUID, displayName: String?, epgOverrideExpected: Bool?, proceed: SourceWriteProceed? = nil
    ) async throws -> SourceEditResult {
        if let proceed, await !proceed() { throw ParentalSensitiveRefusal(area: .sourceManagement) }
        try failIfInjected(.applyEdit)
        let descriptor = FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })
        let rows = try modelContext.fetch(descriptor)
        guard !rows.isEmpty else { return .missing }
        for source in rows {
            if let displayName { source.displayName = displayName }
            if let epgOverrideExpected {
                if epgOverrideExpected {
                    if source.epgOverrideSetAt == nil { source.epgOverrideSetAt = .now }
                } else {
                    source.epgOverrideSetAt = nil
                }
            }
        }
        do {
            try modelContext.saveUnlessResetting()
        } catch {
            modelContext.rollback()
            throw error
        }
        // Nach dem Commit nur noch aus den bereits geladenen Zeilen (Zeile 11): ein Lesefehler darf ein
        // gespeichertes Ergebnis nie als Fehler erscheinen lassen.
        return .written(SourceSnapshot(copying: Self.authoritativeRow(in: rows) ?? rows[0]))
    }

    /// Legt eine Quelle **atomar** an: Name, Referenz und Marker in einem Speichervorgang, Rollback bei
    /// Speicherfehler (Plan 9b). Nach Erfolg gibt es keinen Folgefehler mehr; die neue ID ist der
    /// Rückgabewert. Mit `proceed` gilt dieselbe Regel wie bei `applyEdit`. Kein Dedupe (`add` bleibt
    /// für Import, Fixture und Seeds).
    func insert(
        id: UUID, kind: SourceKind, displayName: String, credentialRef: UUID?,
        epgOverrideExpected: Bool?, proceed: SourceWriteProceed? = nil
    ) async throws -> SourceSnapshot {
        if let proceed, await !proceed() { throw ParentalSensitiveRefusal(area: .sourceManagement) }
        try failIfInjected(.insert)
        let source = Source(kind: kind, displayName: displayName, credentialRef: credentialRef)
        source.id = id
        if epgOverrideExpected == true { source.epgOverrideSetAt = .now }
        modelContext.insert(source)
        do {
            try failIfInjected(.insertSave)
            try modelContext.saveUnlessResetting()
        } catch {
            modelContext.rollback()
            throw error
        }
        return SourceSnapshot(copying: source)
    }

    /// Liest Zielzeile und weitere Beleger derselben `credentialRef` in einem gemeinsamen
    /// Datenbank-Fetch (B-905 PR 7c): liefert `nil`, wenn die maßgebliche Zeile fehlt,
    /// nicht auf `expectedRef` zeigt oder eine andere Quellen-ID `expectedRef` mitbenutzt.
    func confirmedUnambiguousSource(id: UUID, expectedRef: UUID) throws -> SourceSnapshot? {
        let ref: UUID? = expectedRef
        let descriptor = FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == id || $0.credentialRef == ref },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        let rows = try modelContext.fetch(descriptor)
        let targetRows = rows.filter { $0.id == id }
        guard let authoritative = Self.authoritativeRow(in: targetRows),
              authoritative.credentialRef == expectedRef else {
            return nil
        }
        let shared = rows.contains { $0.id != id && $0.credentialRef == expectedRef }
        return shared ? nil : SourceSnapshot(copying: authoritative)
    }

    // MARK: Testnaht

    /// Wo ein Test einen Speicherfehler erzwingt (`@testable`). In Produktion immer `nil`.
    enum InjectedFailure: Sendable { case delete, applyEdit, insert, insertSave }
    private var injectedFailure: InjectedFailure?
    struct InjectedStoreFailure: Error {}

    func setInjectedFailure(_ failure: InjectedFailure?) { injectedFailure = failure }

    /// Lesefehler nach dem n-ten Aufruf von `authoritativeSource` (Zeile 11: Rücklesung nach dem Speichern).
    private var authoritativeReads = 0
    private var failingAuthoritativeReadsAfter: Int?
    func failAuthoritativeReads(after count: Int?) {
        authoritativeReads = 0
        failingAuthoritativeReadsAfter = count
    }

    private func failIfInjected(_ point: InjectedFailure) throws {
        if injectedFailure == point { throw InjectedStoreFailure() }
    }

    /// Sucht eine exakte Dublette (gleiche kind + displayName + credentialRef).
    /// `#Predicate` unterstützt weder erfasste Enum-Werte noch `.rawValue`-KeyPath-Zugriffe auf
    /// `SourceKind` (SwiftData-Schema-Reflection kennt nur Model-Properties direkt) — deshalb wird
    /// nur nach `displayName` + `credentialRef` gefiltert (Predicate-fähig) und `kind` anschließend
    /// in Swift-Code verglichen.
    private func existingDuplicateID(
        kind: SourceKind, displayName: String, credentialRef: UUID?
    ) throws -> UUID? {
        let descriptor = FetchDescriptor<Source>(
            predicate: #Predicate { source in
                source.displayName == displayName && source.credentialRef == credentialRef
            }
        )
        return try modelContext.fetch(descriptor).first { $0.kind == kind }?.id
    }
}

/// Ausgang der Zeilenlöschung (Plan 9b). Nur modulintern: Aufrufer sehen `SourceDeleteResult`.
enum SourceRowDeletion: Sendable, Equatable {
    /// Alle Zeilen der ID sind weg; `credentialRefs` sind die Referenzen aller entfernten Zeilen.
    case removed(credentialRefs: [UUID])
    case alreadyMissing
    case refused(rowPresent: Bool)
}

/// Ausgang einer Zeilenänderung (Plan 9b): geschrieben oder Zeile weg.
enum SourceEditResult: Sendable, Equatable {
    case written(SourceSnapshot)
    case missing
}
