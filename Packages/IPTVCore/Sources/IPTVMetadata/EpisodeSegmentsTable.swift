import Foundation
import IPTVModels
import SwiftData

/// Eine gelesene Zeile der Tabelle (B-907).
struct StoredEpisodeSegments: Sendable, Equatable {
    var reference: EpisodeSegmentReference
    var segments: EpisodeSegments
    var noFlags: IntroDBNoFlags
    var kind: EpisodeSegmentsResultKind
    var fetchedAt: Date
    var boundFromTrustedContext: Bool
}

/// Die Zeilen der Abschnittsmarken (B-907) als **synchrone** Funktionen über einem übergebenen
/// `ModelContext`. **Kein eigener Actor:** Den Kontext besitzt allein `EpisodeSegmentService`, und jeder
/// schreibende Aufruf geschieht dort im zugelassenen Abschnitt ohne `await`.
///
/// Der Speicherweg ist `saveUnlessResetting()` — er trägt die Reset-Zusage (`ResetWriteCoverage`) auch dann,
/// wenn eine Sperre mitten in einem Abschnitt zufällt: Der Aufruf wirft, die Mutation wird zurückgerollt.
///
/// **Frische und Referenzgleichheit entscheidet der Aufrufer**; die Tabelle liefert auch Veraltetes und
/// Fremdes, denn veraltete Marken bleiben bei Fehler oder ohne Netz nutzbar (Plan 3.4) und die Referenz
/// vergleicht der Dienst (Plan 11, A5).
struct EpisodeSegmentsTable {
    let context: ModelContext

    // MARK: - Lesen

    /// `nil`, wenn es keine Zeile gibt oder ihre Referenz unlesbar ist.
    func stored(sourceID: UUID, streamID: String) throws -> StoredEpisodeSegments? {
        guard let row = try existingRow(sourceID: sourceID, streamID: streamID), let reference = row.reference
        else { return nil }
        return StoredEpisodeSegments(
            reference: reference, segments: row.segments,
            noFlags: IntroDBNoFlags(intro: row.noIntro, recap: row.noRecap, outro: row.noOutro),
            kind: row.resultKind, fetchedAt: row.fetchedAt, boundFromTrustedContext: row.boundFromTrustedContext
        )
    }

    /// Gehört die Zeile dieser Folge zu einer **anderen** (oder unlesbaren) Referenz als `reference`?
    func isBoundToOther(sourceID: UUID, streamID: String, reference: EpisodeSegmentReference) throws -> Bool {
        guard let row = try existingRow(sourceID: sourceID, streamID: streamID) else { return false }
        return row.reference != reference
    }

    func count() throws -> Int {
        try context.fetchCount(FetchDescriptor<CachedEpisodeSegments>())
    }

    /// Alle Quellen, die Zeilen haben. Holt nur die Spalte `sourceID`, nicht die Zeilen.
    func sourceIDs() throws -> Set<UUID> {
        var descriptor = FetchDescriptor<CachedEpisodeSegments>()
        descriptor.propertiesToFetch = [\.sourceID]
        return Set(try context.fetch(descriptor).map(\.sourceID))
    }

    // MARK: - Schreiben

    /// Führt `body` aus und speichert danach genau einmal (`saveUnlessResetting`). **Jeder Wurf rollt zurück** —
    /// auch einer vor dem Speichern, denn sonst bliebe die halbe Änderung im langlebigen Kontext liegen und
    /// würde beim nächsten erfolgreichen Speichern mitgeschrieben.
    func transact<T>(_ body: () throws -> T) throws -> T {
        do {
            let result = try body()
            try context.saveUnlessResetting()
            return result
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Trägt eine Antwort ein. Eine Zeile mit anderer Referenz wird dabei ersetzt, nicht ergänzt.
    func store(
        _ outcome: IntroDBOutcome, sourceID: UUID, streamID: String, reference: EpisodeSegmentReference,
        fetchedAt: Date
    ) throws {
        try transact {
            try stage(outcome, sourceID: sourceID, streamID: streamID, reference: reference, fetchedAt: fetchedAt)
        }
    }

    /// Alles von `store` bis vor dem Speichern — einschließlich des Räumens über dem Deckel. Der Aufrufer
    /// speichert (und rollt bei Wurf zurück), siehe `transact`.
    func stage(
        _ outcome: IntroDBOutcome, sourceID: UUID, streamID: String, reference: EpisodeSegmentReference,
        fetchedAt: Date
    ) throws {
        let row = try row(sourceID: sourceID, streamID: streamID)
        Self.bind(row, to: reference)
        switch outcome {
        case .found(let segments, let flags):
            row.setSegments(segments)
            Self.apply(flags, to: row)
            row.resultKind = .found
        case .notFound(let flags):
            row.setSegments(EpisodeSegments())
            Self.apply(flags, to: row)
            row.resultKind = .notFound
        case .invalid:
            row.setSegments(EpisodeSegments())
            Self.apply(IntroDBNoFlags(), to: row)
            row.resultKind = .invalid
        }
        row.boundFromTrustedContext = true
        row.fetchedAt = fetchedAt
        // Einfügen und das nötige Entfernen über dem Deckel gehen in **einem** Speichern.
        _ = try deleteOverflow(keeping: row)
    }

    /// **Bindet die Folge an eine neue Referenz** (A5): Hat die Folge schon eine Zeile mit anderer oder
    /// unlesbarer Referenz, werden Referenz und Marken im selben Schnitt ersetzt — die Zeile gilt danach als
    /// „noch nie abgerufen“ (`fetchedAt` ganz weit zurück), liefert keine Marken und löst einen Abruf aus.
    /// Ohne Zeile oder bei gleicher Referenz geschieht nichts. `true`, wenn etwas geändert wurde.
    @discardableResult
    func bind(sourceID: UUID, streamID: String, reference: EpisodeSegmentReference) throws -> Bool {
        try transact { try stageBind(sourceID: sourceID, streamID: streamID, reference: reference) }
    }

    /// `bind` bis vor dem Speichern; der Aufrufer speichert (siehe `transact`).
    func stageBind(sourceID: UUID, streamID: String, reference: EpisodeSegmentReference) throws -> Bool {
        guard let row = try existingRow(sourceID: sourceID, streamID: streamID), row.reference != reference
        else { return false }
        Self.bind(row, to: reference)
        row.setSegments(EpisodeSegments())
        Self.apply(IntroDBNoFlags(), to: row)
        row.resultKind = .notFound
        row.boundFromTrustedContext = true
        row.fetchedAt = .distantPast
        return true
    }

    /// Löscht alle Zeilen einer Quelle (Quelle entfernt), in gedeckelten Stapeln.
    func remove(sourceID: UUID) throws {
        while true {
            var descriptor = FetchDescriptor<CachedEpisodeSegments>(predicate: #Predicate { $0.sourceID == sourceID })
            descriptor.fetchLimit = IntroDBGateRules.trimBatchSize
            let rows = try context.fetch(descriptor)
            if rows.isEmpty { return }
            try transact { for row in rows { context.delete(row) } }
        }
    }

    /// Räumt Zeilen, deren letzter Abruf vor `cutoff` liegt, gedeckelt (höchstens `maxPruneBatches` Stapel).
    func pruneStale(before cutoff: Date) throws {
        for _ in 0..<IntroDBGateRules.maxPruneBatches {
            var descriptor = FetchDescriptor<CachedEpisodeSegments>(
                predicate: #Predicate { $0.fetchedAt < cutoff }, sortBy: [SortDescriptor(\.fetchedAt)]
            )
            descriptor.fetchLimit = IntroDBGateRules.trimBatchSize
            let rows = try context.fetch(descriptor)
            if rows.isEmpty { return }
            try transact { for row in rows { context.delete(row) } }
            if rows.count < IntroDBGateRules.trimBatchSize { return }
        }
    }

    /// Räumt auf den Zeilendeckel: älteste Zeilen (nach `fetchedAt`, indexgestützt) zuerst, höchstens ein
    /// Stapel je Aufruf.
    func trimToLimit() throws {
        // Ohne Überzahl kein Speichern (ein leerer Save würde während eines Resets nur werfen).
        guard try count() > IntroDBGateRules.rowLimit else { return }
        try transact { _ = try deleteOverflow(keeping: nil) }
    }

    /// Markiert die ältesten Zeilen über dem Deckel zum Löschen (höchstens ein Stapel), **ohne zu speichern**;
    /// die Zählung schließt ungespeicherte Einfügungen ein. `keeping` wird nie gelöscht. `true`, wenn etwas
    /// markiert wurde.
    private func deleteOverflow(keeping kept: CachedEpisodeSegments?) throws -> Bool {
        let count = try count()
        guard count > IntroDBGateRules.rowLimit else { return false }
        var descriptor = FetchDescriptor<CachedEpisodeSegments>(sortBy: [SortDescriptor(\.fetchedAt)])
        descriptor.fetchLimit = min(count - IntroDBGateRules.rowLimit, IntroDBGateRules.trimBatchSize) + 1
        var remaining = count - IntroDBGateRules.rowLimit
        for row in try context.fetch(descriptor) where remaining > 0 && row !== kept {
            context.delete(row)
            remaining -= 1
        }
        return true
    }

    // MARK: - Intern

    private func existingRow(sourceID: UUID, streamID: String) throws -> CachedEpisodeSegments? {
        var descriptor = FetchDescriptor<CachedEpisodeSegments>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.streamID == streamID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Die Zeile der Folge; eine neue, schon eingefügte, wenn es keine gibt.
    private func row(sourceID: UUID, streamID: String) throws -> CachedEpisodeSegments {
        if let row = try existingRow(sourceID: sourceID, streamID: streamID) { return row }
        let row = CachedEpisodeSegments(sourceID: sourceID, streamID: streamID)
        context.insert(row)
        return row
    }

    private static func bind(_ row: CachedEpisodeSegments, to reference: EpisodeSegmentReference) {
        row.imdbID = reference.imdbID
        row.season = reference.numbering.season
        row.episode = reference.numbering.episode
    }

    private static func apply(_ flags: IntroDBNoFlags, to row: CachedEpisodeSegments) {
        row.noIntro = flags.intro
        row.noRecap = flags.recap
        row.noOutro = flags.outro
    }
}
