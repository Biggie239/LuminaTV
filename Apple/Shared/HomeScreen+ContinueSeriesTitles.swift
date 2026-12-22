import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-4b (Plan §30.b D 6 und 7, §30.o): die Serien des Blocklaufs der Weiterschauen-Reihe. Eine Serie in mehreren
// Fassungen erscheint als **eine** Karte; der jüngste Stand des Titels entscheidet. Die Identität kommt allein aus dem Anker
// (`TitleListAnchors`), die Entscheidung „Anker oder heutige Regel“ steht in `titleBundleIdentity`. Alles läuft synchron und
// ohne `await`: Zeilen, Anker und Urteil eines Laufs stammen aus demselben Zug.

/// Ein Serienplatz des Blocklaufs: die Bündel-Identität und ob er zählt. Ein Unterdrücker einer Xtream-Serie zählt unter
/// greifender Sperre nur mit freier, gelisteter Elternserie (O8, Q3); sonst gilt das Urteil der Emission.
struct SeriesVerdict {
    let identity: AnyHashable?
    let counts: Bool
}

extension HomeContinueTitles {
    /// Die Elternserien der gestempelten Xtream-Folgen je (Quelle, Serientitel), **blockunabhängig** über die ganze Planfolge
    /// (F-12): Sie sind die Eingabe der Vereinigung (`TitleContinueFold.unified`) für eine ungestempelte Folge desselben Titels.
    static func stampedParents(in planned: [Slot]) -> [HomeContent.SeriesProgressTitleKey: [TitleListAnchors.Row]] {
        var result: [HomeContent.SeriesProgressTitleKey: [TitleListAnchors.Row]] = [:]
        for slot in planned where slot.row.kind == .series {
            guard let parent = slot.row.parentSeriesStreamID, let title = slot.row.episodeSeriesTitle, !title.isEmpty else { continue }
            let key = HomeContent.SeriesProgressTitleKey(sourceID: slot.key.sourceID, title: title)
            guard result[key]?.contains(where: { $0.streamID == parent }) != true else { continue }
            result[key, default: []].append(TitleListAnchors.Row(streamID: parent, storedTitleKey: slot.row.titleKey))
        }
        return result
    }

    /// Das Urteil je Serienplatz des Blocks (nur Zeilen mit Emission): Xtream über die Elternserie (gestempelt) oder die
    /// Vereinigung (ungestempelt), M3U über das Verzeichnis. Je Quelle **ein** Ankerabruf für die Elternserien und einer für
    /// das Verzeichnis. Ein Lesefehler und ein nicht aktueller Stempel heißen: keine Identität, also die heutige Regel.
    static func seriesVerdicts(
        of block: [Slot], emissions: [ContinueEmission?], siblings: [HomeContent.SeriesProgressTitleKey: [TitleListAnchors.Row]],
        inputs: Inputs, hands: Hands
    ) -> [Int: SeriesVerdict] {
        var xtream: [UUID: [Int]] = [:]
        var directory: [UUID: [Int]] = [:]
        for (position, slot) in block.enumerated() where slot.row.kind == .series && emissions[position] != nil {
            let sourceID = slot.key.sourceID
            if inputs.hasEpisodeRows(sourceID) { directory[sourceID, default: []].append(position) } else {
                xtream[sourceID, default: []].append(position)
            }
        }
        var result: [Int: SeriesVerdict] = [:]
        for (sourceID, positions) in xtream {
            result.merge(xtreamVerdicts(
                positions, in: block, emissions: emissions, sourceID: sourceID, siblings: siblings, inputs: inputs, hands: hands
            )) { first, _ in first }
        }
        for (sourceID, positions) in directory {
            result.merge(directoryVerdicts(positions, in: block, emissions: emissions, sourceID: sourceID, hands: hands)) { first, _ in first }
        }
        return result
    }

    private static func xtreamVerdicts( // swiftlint:disable:this function_parameter_count
        _ positions: [Int], in block: [Slot], emissions: [ContinueEmission?], sourceID: UUID,
        siblings: [HomeContent.SeriesProgressTitleKey: [TitleListAnchors.Row]], inputs: Inputs, hands: Hands
    ) -> [Int: SeriesVerdict] {
        // Die Zeilen des Abrufs: die Elternserien der gestempelten Folgen des Blocks, dazu für jede ungestempelte Folge die
        // Elternserien ihrer gestempelten Geschwister (auch aus anderen Blöcken).
        var rows: [TitleListAnchors.Row] = []
        func add(_ row: TitleListAnchors.Row) { if !rows.contains(where: { $0.streamID == row.streamID }) { rows.append(row) } }
        for position in positions {
            let progress = block[position].row
            if let parent = progress.parentSeriesStreamID { add(TitleListAnchors.Row(streamID: parent, storedTitleKey: progress.titleKey)) } else {
                (siblings[titleKey(progress, sourceID)] ?? []).forEach(add)
            }
        }
        let identities: [String: TitleListIdentity] = rows.isEmpty ? [:] : ((try? hands.parents(rows, sourceID))?.identities ?? [:])
        var result: [Int: SeriesVerdict] = [:]
        for position in positions {
            let slot = block[position]
            let anchored: TitleListIdentity?
            if let parent = slot.row.parentSeriesStreamID {
                anchored = identities[parent]
            } else {
                // Q3: Nur Geschwister, deren Elternserie eine Identität bekam, gehen in die Vereinigung; alle übrigen werden ignoriert.
                let keys = (siblings[titleKey(slot.row, sourceID)] ?? []).compactMap { identities[$0.streamID]?.titleKey }
                anchored = TitleContinueFold.unified(parentKeys: keys).flatMap {
                    TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: $0)
                }
            }
            // O8: Unter greifender Sperre zählt ein Unterdrücker nur als gestempelte Zeile mit freier, gelisteter Elternserie.
            let stamped = slot.row.parentSeriesStreamID != nil
            let counts = slot.state == .open || !inputs.isEnforcing || (stamped && anchored != nil)
            result[position] = SeriesVerdict(
                identity: HomeContent.titleBundleIdentity(anchored: anchored, fallback: emissions[position]?.seriesIdentity), counts: counts
            )
        }
        return result
    }

    private static func directoryVerdicts(
        _ positions: [Int], in block: [Slot], emissions: [ContinueEmission?], sourceID: UUID, hands: Hands
    ) -> [Int: SeriesVerdict] {
        let refs = Dictionary(uniqueKeysWithValues: positions.compactMap { position in
            directoryRef(of: emissions[position], sourceID: sourceID).map { (position, $0) }
        })
        let identities: [SeriesDirectoryRef: TitleListIdentity] = refs.isEmpty
            ? [:] : ((try? hands.directories(Array(Set(refs.values)), sourceID))?.identities ?? [:])
        var result: [Int: SeriesVerdict] = [:]
        for position in positions {
            // K1 an einer Stelle (`TitleFavoriteMembership`): Eine fremde gespeicherte Kennung heißt keine Identität.
            let anchored = refs[position].flatMap { identities[$0] }.flatMap {
                TitleFavoriteMembership.storedKeyAgrees(block[position].row.titleKey, titleKey: $0.titleKey) ? $0 : nil
            }
            result[position] = SeriesVerdict(
                identity: HomeContent.titleBundleIdentity(anchored: anchored, fallback: emissions[position]?.seriesIdentity), counts: true
            )
        }
        return result
    }

    private static func directoryRef(of emission: ContinueEmission?, sourceID: UUID) -> SeriesDirectoryRef? {
        guard case .episode(_, let channel?, _, _, _)? = emission?.entry, let seriesKey = channel.seriesKey else { return nil }
        return SeriesDirectoryRef(sourceID: sourceID, groupTitle: channel.groupTitle, seriesKey: seriesKey)
    }

    private static func titleKey(_ row: WatchProgress, _ sourceID: UUID) -> HomeContent.SeriesProgressTitleKey {
        HomeContent.SeriesProgressTitleKey(sourceID: sourceID, title: row.episodeSeriesTitle ?? "")
    }

    // MARK: - Die produktiven Anker

    /// Die Elternserien in einer eigenen Klammer: Art `.series`, **`.requireListedRow`** (F-5). Eine Elternserie in einer
    /// ausgeblendeten Kategorie bekommt keine Identität: Sie vertritt nicht und unterdrückt nicht (L-27).
    static func parentReading(
        in context: ModelContext, rows: [TitleListAnchors.Row], sourceID: UUID, locks: ContentLockSnapshot, mode: TitleListMode
    ) throws -> TitleListAnchors.Reading {
        try TitleListAnchors.channels(
            in: context, rows: rows, sourceID: sourceID, kind: .series, locks: locks, mode: mode, listing: .requireListedRow
        )
    }

    /// Die Verzeichniszeilen der M3U-Serien: Die Emission hat die Zeile schon gefiltert (`.rowsAreListed`).
    static func directoryReading(
        in context: ModelContext, refs: [SeriesDirectoryRef], sourceID: UUID, locks: ContentLockSnapshot, mode: TitleListMode
    ) throws -> TitleListAnchors.DirectoryReading {
        try TitleListAnchors.directories(in: context, refs: refs, sourceID: sourceID, locks: locks, mode: mode, listing: .rowsAreListed)
    }
}
