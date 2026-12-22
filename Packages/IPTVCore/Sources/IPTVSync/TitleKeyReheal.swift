import Foundation
import SwiftData
import IPTVModels

/// **Nachrechnen der Titel-Kennungen für den Bestand** (B-908, Plan 3.3) — Muster
/// `SeriesDirectoryReheal`. Ein Katalog, der vor B-908 importiert wurde, trägt `titleKey == ""`
/// und keinen Stempel; solange das so ist, gilt die Quelle als nicht zusammengefasst. Dieser Lauf
/// rechnet die Kennungen **ohne Netz** aus den vorhandenen Zeilen nach, **abseits des
/// Hauptthreads** (der Aufruf läuft auf dem eigenen Aktor, `SeriesDirectoryHealCoordinator`
/// startet ihn im Hintergrund) und **in Stapeln** (Regel 7), und stempelt erst nach dem letzten.
///
/// **Zwei Runden je Art.** Die Zuordnung hängt von allen Zeilen der (Quelle, Art) ab
/// (`TitleGrouping.assign`), ein Stapel allein genügt nicht. Runde 1 liest die Zeilen gestapelt
/// und sammelt je Zeile die Eingabe und ihre Zeilenkennung (`PersistentIdentifier`); dann folgt
/// die Rechnung im Speicher. Runde 2 liest dieselben Stapel erneut und schreibt abweichende
/// Kennungen zurück. Dass Runde 2 dieselben Zeilen sieht wie Runde 1, wird **nachgeprüft**
/// (Zeilenkennung je Position), nicht angenommen.
///
/// **Die Schutzbedingung dieser Datei:** *Es wird nur geschrieben, was zu der Generation gehört,
/// für die gerechnet wurde.* Sie wird an jeder Schreibstelle geprüft, nicht am Auslöser:
/// - vor **jedem** Stapel beider Runden: die Generation der Art ist unverändert
///   (`requireStable`), und es lief weder ein Import (`ImportActivityRegistry.mayCommit`) noch
///   wurde die Quelle gelöscht (`requireSourceRow`);
/// - vor dem **Stempel**: dieselbe Prüfung noch einmal, im Schreibtor, im selben `save()` — und
///   zwar **nach** der Meta-Konsolidierung, die dort mitläuft: Sie darf den Marker der Art nicht
///   auf eine andere Generation ziehen, als gerechnet wurde. Doppelte Meta-Zeilen werden deshalb
///   schon **vor dem ersten Scan** auf eine gebracht (`consolidateSourceMeta`); die Prüfung am
///   Stempel fängt nur ein erst später entstandenes Duplikat.
/// Ein Verstoß verwirft den Lauf still (`superseded`); der Stempel bleibt aus, der nächste Start
/// rechnet erneut. Ein Abbruch (`CancellationError`) setzt nie einen Stempel — er steht ganz am
/// Ende und wird nur nach dem letzten Stapel erreicht.
///
/// **Idempotent:** Es wird nur bei abweichender Kennung geschrieben; ein zweiter Lauf über einen
/// fertig gestempelten Bestand endet am Stempel, ohne Zeilen zu lesen.
extension ChannelCacheRepository {
    /// Stapelgröße beider Runden — wie die Insert-Stapel des Imports.
    static let titleKeyBatchSize = 2000

    /// Das Ziel eines Reheal-Durchgangs: eine Art der Kanal-Tabelle oder das M3U-Serienverzeichnis.
    private enum RehealTarget: Equatable {
        case channels(ChannelKind)
        case directory

        /// Die Art, deren Generationsmarker den Bestand bestimmt (das Verzeichnis schwenkt mit
        /// `.series` um).
        var markerKind: ChannelKind {
            switch self {
            case .channels(let kind): kind
            case .directory: .series
            }
        }
    }

    /// Der Lauf wurde von einem Import, einem Generationswechsel oder einer abweichenden
    /// Zeilenfolge überholt und ist zu verwerfen. Kein Fehler für den Aufrufer.
    private struct Superseded: Error {}

    /// `true`, wenn mindestens ein Bestand dieser Quelle (Film, Serie, M3U-Serienverzeichnis) noch
    /// nicht mit der aktuellen Regelfassung nachgerechnet ist. Billig: eine Meta-Lesung.
    public func needsTitleKeyReheal(sourceID: UUID) throws -> Bool {
        try rehealTargets(sourceID: sourceID).isEmpty == false
    }

    private func rehealTargets(sourceID: UUID) throws -> [RehealTarget] {
        var targets: [RehealTarget] = []
        for kind in [ChannelKind.vod, .series]
        where try !ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext) {
            targets.append(.channels(kind))
        }
        if try !ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) {
            targets.append(.directory)
        }
        return targets
    }

    /// Rechnet die Kennungen des Bestands nach, wo der Stempel fehlt. Wirft nur Abbruch und echte
    /// Lesefehler; ein überholter Lauf endet leise ohne Stempel.
    ///
    /// **`onStamped` meldet den Abschluss** (B-908): Ein geschriebener Stempel macht aus
    /// einer ungebündelten Gruppenlesung (`stand == nil`) eine gebündelte; jede Fläche, die vorher
    /// ungebündelt las, braucht dafür einen Nachlauf. Der Rückruf läuft **höchstens einmal je Aufruf**,
    /// **nach** dem gespeicherten Stempel und nur, wenn mindestens einer gespeichert wurde — auch dann,
    /// wenn ein späteres Ziel durch Abbruch endet (der frühere Stempel gilt trotzdem). Ein überholter
    /// oder abgebrochener Lauf ohne Stempel ruft nichts.
    public func rehealTitleKeysIfNeeded(
        sourceID: UUID, onStamped: @Sendable () -> Void = {}
    ) async throws {
        try await rehealTitleKeys(sourceID: sourceID, onStamped: onStamped)
    }

    /// Mit Testnaht `afterBatch` (Muster `swapForTest`): läuft nach jedem Stapel beider Runden und
    /// erlaubt einem Test, genau dort einen Import oder Generationswechsel einzuschieben.
    func rehealTitleKeys(
        sourceID: UUID, batchSize: Int = ChannelCacheRepository.titleKeyBatchSize,
        afterBatch: (ModelContext) throws -> Void = { _ in },
        onStamped: @Sendable () -> Void = {}
    ) async throws {
        // Während eines Imports ist ein fehlender Stempel der Zwischenstand des laufenden
        // Schreibens (Begründung: `ImportActivityRegistry`): Der Import berechnet die Kennungen
        // selbst und stempelt im Umschwenk.
        guard !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return }
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)
        // Gesetzt erst, nachdem `reheal` zurückkehrte: Das ist erst nach dem gespeicherten Stempel der Fall
        // (`saveUnlessResetting` wirft bei Reset, Fehler und Abbruch vorher).
        var stamped = false
        defer { if stamped { onStamped() } }
        do {
            let pending = try rehealTargets(sourceID: sourceID)
            guard !pending.isEmpty else { return }
            // Erst die Meta-Zeilen auf eine bringen, DANN die Scan-Identität (Generation) lesen:
            // Mit doppelten Altzeilen liest `activeGeneration` die jüngste, die Konsolidierung
            // zieht aber Marker älterer Zeilen nach — gerechnet würde sonst für eine andere
            // Generation, als der Stempel danach behauptet.
            try await consolidateSourceMeta(sourceID: sourceID, token: token)
            for target in pending {
                // M3U-Serien: Solange die Serien-Ableitung veraltet ist, steht in `seriesKey`
                // noch nicht, welche Zeilen Folgenzeilen sind. Erst nach `SeriesDirectoryReheal`.
                if target != .channels(.vod), try needsSeriesDirectoryHeal(sourceID: sourceID) { continue }
                try await reheal(
                    target, sourceID: sourceID, token: token, batchSize: batchSize,
                    afterBatch: afterBatch
                )
                stamped = true
            }
        } catch is Superseded {
            return
        }
    }

    private func reheal(
        _ target: RehealTarget, sourceID: UUID, token: ImportActivityScanToken, batchSize: Int,
        afterBatch: (ModelContext) throws -> Void
    ) async throws {
        let generation = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: target.markerKind, in: modelContext
        )
        let stable = { try self.requireStable(target, sourceID, generation, token) }

        // Runde 1: lesen und rechnen.
        var entries: [TitleGroupingEntry] = []
        var rowIDs: [PersistentIdentifier] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            try stable()
            let batch = try readBatch(target, sourceID, generation, offset: offset, limit: batchSize)
            if batch.entries.isEmpty { break }
            entries += batch.entries
            rowIDs += batch.ids
            offset += batch.entries.count
            try afterBatch(modelContext)
            await Task.yield()
        }
        let keys = TitleGrouping.assign(entries)

        // Runde 2: schreiben, jeder Stapel im Schreibtor mit eigener Prüfung.
        offset = 0
        while offset < rowIDs.count {
            try Task.checkCancellation()
            let expected = Array(rowIDs[offset..<min(offset + batchSize, rowIDs.count)])
            try await withTitleKeyWriteAccess(sourceID: sourceID) {
                try stable()
                try writeBatch(target, sourceID, generation, StampBatch(
                    offset: offset, expected: expected,
                    keys: Array(keys[offset..<(offset + expected.count)])
                ))
            }
            offset += expected.count
            try afterBatch(modelContext)
            await Task.yield()
        }

        // Stempel: erst nach dem letzten Stapel, im Tor, mit derselben Prüfung.
        try Task.checkCancellation()
        try await withTitleKeyWriteAccess(sourceID: sourceID) {
            try stable()
            guard let meta = try consolidatedSourceMeta(sourceID: sourceID) else { throw Superseded() }
            // Die Konsolidierung kann hier doch noch Marker verschieben (ein Duplikat, das nach dem
            // Start entstand): Dann gehören die gerechneten Zeilen nicht zur sichtbaren Generation,
            // und der Stempel bliebe falsch. Geprüft wird am Wert, den dieses `save()` schreibt;
            // der Wurf verwirft die Konsolidierung mit (Rollback im Tor).
            guard meta.activeChannelGeneration(for: target.markerKind) == generation else { throw Superseded() }
            switch target {
            case .channels(let kind): meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind)
            case .directory: meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
            }
            try modelContext.saveUnlessResetting()
        }
    }

    /// Bringt doppelte Meta-Zeilen der Quelle auf eine, im Schreibtor und mit eigenem `save()`,
    /// **bevor** der Lauf die Generation liest, für die er rechnet.
    private func consolidateSourceMeta(sourceID: UUID, token: ImportActivityScanToken) async throws {
        try await withTitleKeyWriteAccess(sourceID: sourceID) {
            guard ImportActivityRegistry.shared.mayCommit(token) else { throw Superseded() }
            _ = try consolidatedSourceMeta(sourceID: sourceID)
            try modelContext.saveUnlessResetting()
        }
    }

    /// Die Schreib-Klammer jedes Stapels: dieselben zwei Tore wie `replaceChannels`, damit ein
    /// Import und ein Stapel nie gleichzeitig schreiben, und die Lebensdauer-Prüfung der Quelle
    /// an der Mutation. Ein Fehler verwirft die ungespeicherten Änderungen des Stapels.
    private func withTitleKeyWriteAccess(
        sourceID: UUID, _ work: () throws -> Void
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                do {
                    try work()
                } catch {
                    modelContext.rollback()
                    throw error
                }
            }
        }
    }

    /// Die Schutzbedingung an der Schreibstelle (siehe Typ-Doku): kein Import dazwischen, und die
    /// Generation der Art ist noch die, für die gerechnet wurde.
    private func requireStable(
        _ target: RehealTarget, _ sourceID: UUID, _ generation: UUID?, _ token: ImportActivityScanToken
    ) throws {
        guard ImportActivityRegistry.shared.mayCommit(token) else { throw Superseded() }
        let current = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: target.markerKind, in: modelContext
        )
        guard current == generation else { throw Superseded() }
    }

    // MARK: - Lesen und Schreiben je Ziel

    /// Ein Schreibstapel: ab welcher Position, welche Zeilen erwartet werden und welche Kennungen
    /// sie bekommen.
    private struct StampBatch {
        let offset: Int
        let expected: [PersistentIdentifier]
        let keys: [String]
    }

    private struct ReadBatch {
        var entries: [TitleGroupingEntry] = []
        var ids: [PersistentIdentifier] = []
    }

    private func readBatch(
        _ target: RehealTarget, _ sourceID: UUID, _ generation: UUID?, offset: Int, limit: Int
    ) throws -> ReadBatch {
        var batch = ReadBatch()
        switch target {
        case .channels(let kind):
            let rows = try modelContext.fetch(ChannelFetch.titleKeyScan(
                sourceID: sourceID, kind: kind, generation: generation,
                limit: limit, offset: offset
            ))
            for row in rows {
                batch.entries.append(Self.groupingEntry(
                    name: row.name, providerTMDBID: row.providerTMDBID, kind: kind,
                    seriesKey: row.seriesKey
                ))
                batch.ids.append(row.persistentModelID)
            }
        case .directory:
            let rows = try modelContext.fetch(SeriesFetch.titleKeyScan(
                scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                limit: limit, offset: offset
            ))
            for row in rows {
                batch.entries.append(Self.groupingEntry(
                    name: row.displayTitle, providerTMDBID: nil, kind: .series, seriesKey: nil
                ))
                batch.ids.append(row.persistentModelID)
            }
        }
        return batch
    }

    /// Schreibt die Kennungen eines Stapels. Die gelesenen Zeilen müssen **genau** die der ersten
    /// Runde sein (Anzahl und Zeilenkennung je Position); sonst wurde der Bestand dazwischen
    /// verändert, und der Lauf wird verworfen — es gibt keinen Weg, eine Kennung auf die falsche
    /// Zeile zu schreiben.
    private func writeBatch(
        _ target: RehealTarget, _ sourceID: UUID, _ generation: UUID?, _ batch: StampBatch
    ) throws {
        let (offset, expected, keys) = (batch.offset, batch.expected, batch.keys)
        switch target {
        case .channels(let kind):
            let rows = try modelContext.fetch(ChannelFetch.titleKeyScan(
                sourceID: sourceID, kind: kind, generation: generation,
                limit: expected.count, offset: offset
            ))
            guard rows.map(\.persistentModelID) == expected else { throw Superseded() }
            for (row, key) in zip(rows, keys) where row.titleKey != key { row.titleKey = key }
        case .directory:
            let rows = try modelContext.fetch(SeriesFetch.titleKeyScan(
                scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                limit: expected.count, offset: offset
            ))
            guard rows.map(\.persistentModelID) == expected else { throw Superseded() }
            for (row, key) in zip(rows, keys) where row.titleKey != key { row.titleKey = key }
        }
        try modelContext.saveUnlessResetting()
    }
}
