import Foundation
import IPTVModels
import SwiftData

/// Die Seite des Snapshots, die die Download-Zustandsmaschine braucht (B-771).
///
/// Der Wert-Typ selbst liegt in `IPTVModels`, weil der Kern ihn lesen muss. Ableiten lässt er
/// sich aber nur hier: Der sichtbare Status entsteht aus dem Versuchsstatus und einem möglichen
/// Verwerfen-Ursprung (`visibleStatus(discardingFrom:)`), und welche Artefakte in einem Status
/// überhaupt liegen dürfen, weiß `DownloadTransition`. Beides bleibt beim Download-Subsystem.
extension DownloadSnapshot {

    public var legalArtifacts: Set<DownloadArtifact> {
        DownloadTransition.legalArtifacts(in: status)
    }

    public var keptStagedAttemptIDs: Set<UUID> {
        var result = retainedAttemptIDs
        if legalArtifacts.contains(.staged), let currentAttemptID {
            result.insert(currentAttemptID)
        }
        return result
    }

    public var keptStoredFileName: String? {
        guard legalArtifacts.contains(.stored) else { return nil }
        return relativeFilePath
    }

    /// Liest den Snapshot einer einzelnen Zeile, die die Oberfläche hält — oder `nil`, wenn sie
    /// nicht mehr lebt.
    ///
    /// **Warum ein Blick in den Speicher statt `isDeleted`:** Löscht der Registry (eigener
    /// Kontext) eine Zeile oder ihren Versuch, vermerkt der Haupt-Kontext der Oberfläche das erst
    /// beim Zusammenführen — die gehaltenen Objekte melden bis dahin `isDeleted == false` und
    /// `modelContext != nil` (belegt im Test), ein Attributzugriff darauf ist aber eine
    /// Assertion (`EXC_BREAKPOINT`), kein `nil`. Absturz am Gerät beim Löschen eines Downloads
    /// (2026-11-04): `DownloadAttempt.attemptID` in diesem Initializer, aufgerufen aus dem
    /// `ForEach` der Downloadliste. Verlässlich ist nur die Frage an den Speicher; sie läuft für
    /// alle Aufrufer durch `liveSnapshots(from:)`.
    public init?(_ download: OfflineDownload) {
        guard let snapshot = Self.liveSnapshots(from: [download]).first else { return nil }
        self = snapshot
    }

    /// Die gebündelte Fassung für alles, was **mehrere** Zeilen auswertet:
    /// Snapshots der noch lebenden Zeilen, in der Reihenfolge von `rows`; tote Zeilen und Zeilen
    /// ohne aktuellen Versuch fehlen.
    ///
    /// **Zwei gezielte Fetches je Kontext, unabhängig von der Zeilenzahl, und nie der Vollbestand:**
    /// Die Zeilen werden über ihre `persistentModelID` abgefragt (das einzige, was an einem
    /// womöglich toten Objekt gelesen wird), die Versuche danach über die `id`s der **lebend
    /// gelesenen** Zeilen. Das Ergebnis besteht aus Werten und wird bei jedem Aufruf neu gebildet —
    /// kein Cache, der Status- oder Löschänderungen verpasst.
    public static func liveSnapshots(from rows: [OfflineDownload]) -> [DownloadSnapshot] {
        liveSnapshots(from: rows, onFetch: {})
    }

    /// Messnaht: `onFetch` läuft vor jedem Fetch, damit ein Test die Anzahl belegen kann.
    public static func liveSnapshots(
        from rows: [OfflineDownload], onFetch: () -> Void
    ) -> [DownloadSnapshot] {
        var wanted: [ObjectIdentifier: (context: ModelContext, ids: [PersistentIdentifier])] = [:]
        var order: [(ObjectIdentifier, PersistentIdentifier)] = []
        for row in rows {
            guard let context = row.modelContext else { continue }
            let key = ObjectIdentifier(context)
            wanted[key, default: (context, [])].ids.append(row.persistentModelID)
            order.append((key, row.persistentModelID))
        }
        var snapshots: [ObjectIdentifier: [PersistentIdentifier: DownloadSnapshot]] = [:]
        for (key, entry) in wanted {
            let rowIDs = entry.ids
            onFetch()
            guard let liveRows = try? entry.context.fetch(FetchDescriptor<OfflineDownload>(
                predicate: #Predicate { rowIDs.contains($0.persistentModelID) }
            )) else { continue }
            let liveIDs = liveRows.map(\.id)
            onFetch()
            guard let liveAttempts = try? entry.context.fetch(FetchDescriptor<DownloadAttempt>(
                predicate: #Predicate { liveIDs.contains($0.downloadID) }
            )) else { continue }
            let attemptsByRow = Dictionary(grouping: liveAttempts, by: \.downloadID)
            for live in liveRows {
                let attempts = attemptsByRow[live.id] ?? []
                guard let current = attempts.first(where: { $0.attemptID == live.currentAttemptID })
                else { continue }
                snapshots[key, default: [:]][live.persistentModelID] =
                    DownloadSnapshot(live, currentAttempt: current, attempts: attempts)
            }
        }
        return order.compactMap { snapshots[$0.0]?[$0.1] }
    }

    public init(
        _ download: OfflineDownload,
        currentAttempt: DownloadAttempt,
        attempts: [DownloadAttempt]
    ) {
        let discardingFrom = currentAttempt.discardingFromStatusRawValue.flatMap(
            DownloadAttemptStatus.init(rawValue:)
        )
        self.init(
            id: download.id,
            streamID: download.streamID,
            sourceID: download.sourceID,
            kind: download.kind,
            displayTitle: download.displayTitle,
            episodeSeriesTitle: download.episodeSeriesTitle,
            containerExtension: download.containerExtension,
            normalizedStreamKey: download.normalizedStreamKey,
            currentAttemptID: currentAttempt.attemptID,
            retainedAttemptIDs: Set(attempts.compactMap {
                $0.attemptID == currentAttempt.attemptID ? nil : $0.attemptID
            }),
            relativeFilePath: currentAttempt.relativeFilePath,
            byteCount: currentAttempt.byteCount,
            expectedByteCount: currentAttempt.expectedByteCount,
            allowsCellular: download.allowsCellular,
            cellularStalled: currentAttempt.cellularStalled,
            cellularSynthesized: currentAttempt.cellularSynthesized,
            status: currentAttempt.status.visibleStatus(discardingFrom: discardingFrom),
            failureReason: currentAttempt.failureReason,
            suspensionReason: currentAttempt.suspensionReason,
            createdAt: download.createdAt,
            providerArtworkURL: download.providerArtworkURL,
            groupTitle: download.groupTitle,
            parentSeriesStreamID: download.parentSeriesStreamID
        )
    }
}
