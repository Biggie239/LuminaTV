import Foundation
import SwiftData
import IPTVModels

/// **Der Schlüssel einer Klasse** (B-908 P7-3b-2, Plan §31.2 „Auslöser und Gedächtnis“, §31.5 A8): der Stand der Welt, unter dem
/// ein Lauf die Klasse abgearbeitet hat. Das Gedächtnis des Koordinators übernimmt und nutzt einen Lauf nur, solange dieser
/// Schlüssel frisch noch gleich ist; jede Größe, die ihn ändert, löst einen neuen Lauf der Klasse aus.
struct StampKey: Sendable, Hashable {
    /// Ein Katalogstand: Art (bei M3U das Serienverzeichnis), aktive Generation und ob der Kennungs-Stempel aktuell ist.
    struct Stand: Sendable, Hashable {
        var kind: ChannelKind
        var directory: Bool
        var generation: UUID?
        var stamped: Bool
    }

    var stands: [Stand]
    /// Nur Fortschritte müssen einen vorübergehend ausgefallenen Abspiel-Stempel nachholen.
    var outage: Int?
    /// Nur Xtream-Folgen: die Listen-Epoche (eine neue gespeicherte Folgenliste ändert, was sich belegen lässt).
    var listEpoch: Int?
    /// Generation des Schreib-Tors (eine neue Öffnung ist ein neuer Stand).
    var writeGeneration: Int
    /// Reset-Epoche: Ein Reset räumt den Bestand, nichts Gemerktes gilt danach.
    var resetEpoch: UInt64

    /// Alle beteiligten Kennungs-Stempel sind aktuell. Ein Lauf unter einem nicht aktuellen Stempel belegt nichts und wird
    /// nie gemerkt: Der Stempel kommt später, der Lauf muss dann wieder laufen.
    var isCurrent: Bool { !stands.isEmpty && stands.allSatisfy(\.stamped) }
}

extension TitleStamping {
    /// Die Schlüssel aller Klassen der Quellart, frisch und synchron gelesen (kein `await`, nur Metazeilen). Leer bei fehlender
    /// Quelle oder Stalker. Läuft ohne Prüfnaht: Eine Zählnaht „kein Zugriff“ meint die Planlesung, nicht diese Abfrage.
    static func currentKeys(sourceID: UUID, in context: ModelContext) throws -> [StampClass: StampKey] {
        var query = FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        query.fetchLimit = 1
        guard let kind = try context.fetch(query).first?.kind else { return [:] }
        let write = TitleGroupingReleaseGate.snapshot.generation
        let reset = ActivityQuiesce.current.epoch
        let outage = StampOutageCounter.shared.value(sourceID: sourceID)
        var keys: [StampClass: StampKey] = [:]
        for cls in classes(for: kind) {
            var stands: [StampKey.Stand] = []
            var listEpoch: Int?
            switch cls {
            case .film:
                stands = [try stand(sourceID, .vod, in: context)]
            case .streamFavorite:
                stands = [try stand(sourceID, .vod, in: context)]
                if kind == .xtream { stands.append(try stand(sourceID, .series, in: context)) }
            case .m3uEpisode, .m3uSeriesFavorite:
                stands = [StampKey.Stand(
                    kind: .series, directory: true,
                    generation: try ChannelFetch.activeGeneration(sourceID: sourceID, kind: .series, in: context),
                    stamped: try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context)
                )]
            case .xtreamEpisode:
                stands = [try stand(sourceID, .series, in: context)]
                listEpoch = SeriesEpisodeListEpoch.current
            }
            let progress = cls == .film || cls == .m3uEpisode || cls == .xtreamEpisode
            keys[cls] = StampKey(
                stands: stands, outage: progress ? outage : nil, listEpoch: listEpoch, writeGeneration: write, resetEpoch: reset
            )
        }
        return keys
    }

    private static func stand(_ sourceID: UUID, _ kind: ChannelKind, in context: ModelContext) throws -> StampKey.Stand {
        StampKey.Stand(
            kind: kind, directory: false,
            generation: try ChannelFetch.activeGeneration(sourceID: sourceID, kind: kind, in: context),
            stamped: try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context)
        )
    }
}
