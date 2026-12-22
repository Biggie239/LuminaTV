import Foundation
import IPTVModels

/// **Die Belegregel der Folgenliste (A7) als reine Funktion** (B-908 P5d, Plan §29.29.2 A, Befund F7): Sie sagt, ob die
/// gespeicherte Folgenliste einer Elternserie eine behauptete Folge (Stream-Kennung, Staffel, Nummer) bestätigt,
/// ihr widerspricht oder gar nichts sagt.
///
/// **Schreibergleich:** Die Regel steht in derselben Reihenfolge und mit denselben Ausdrücken wie im Schreiber
/// (`WatchProgressRepository.episodeListAllows`, `+TitleStamp.swift`), der unberührt bleibt. Ein Paritätstest
/// (`EpisodeListEvidenceParityTests`, BL-P) hält beide gleich. Die Reihenfolge ist wesentlich:
/// 1. Keine Liste: `.absent` — noch vor jeder Prüfung der Kennung.
/// 2. Falsche Nutzlast-Version, Nutzlast **als Ganzes** nicht dekodierbar (auch bei beschädigtem Nebenfeld) oder
///    Kennung nicht numerisch: `.contradicts`.
/// 3. Nicht genau ein Treffer für die Kennung: `.contradicts`.
/// 4. Staffel (`item.season ?? season.number`) und Nummer gleich: `.confirms`, sonst `.contradicts`.
/// 5. Bei mehreren Zeilen derselben Serie entscheidet die jüngste (`newest`); das Alter spielt keine Rolle.
///
/// Ein schlanker Decoder wäre nicht schreibergleich (er könnte ein Nutzlast-Stück lesen, das der Schreiber ablehnt);
/// `stored` dekodiert deshalb die volle `SeriesEpisodeListPayload` **einmal** und baut daraus einen Index.
enum EpisodeListEvidence {
    enum Verdict: Sendable, Equatable { case absent, confirms, contradicts }

    /// Wie das Fehlen einer Liste zählt (V2): `.absentCounts` lässt fehlend und bestätigt zu, `.confirmedOnly` nur bestätigt.
    enum Policy: Sendable { case absentCounts, confirmedOnly }

    /// Die Politik des Lesers. Der Schreiber läuft mit `.absentCounts` (keine Liste ist kein Widerspruch).
    static let readPolicy: Policy = .absentCounts

    /// Eine gespeicherte Listenzeile in der Form, die die Regel braucht.
    struct Row: Sendable, Equatable {
        let fetchedAt: Date
        let payloadVersion: Int
        let payload: Data

        init(fetchedAt: Date, payloadVersion: Int, payload: Data) {
            self.fetchedAt = fetchedAt
            self.payloadVersion = payloadVersion
            self.payload = payload
        }

        init(_ stored: CachedSeriesEpisodeList) {
            self.init(fetchedAt: stored.fetchedAt, payloadVersion: stored.payloadVersion, payload: stored.payload)
        }
    }

    /// Ein Treffer der Folgen-Kennung: Staffel (Folge vor Staffelblock) und Nummer der Folge.
    struct Hit: Sendable, Equatable {
        let season: Int
        let number: Int?
    }

    /// Folgen-Kennung → **alle** Treffer in allen Staffelblöcken (Mehrdeutigkeit bleibt sichtbar).
    struct Index: Sendable, Equatable {
        let hits: [Int: [Hit]]
    }

    enum Stored: Sendable, Equatable {
        case none
        case unreadable
        case list(Index)
    }

    /// Die jüngste Zeile — derselbe Ausdruck wie der Schreiber (`max(by: fetchedAt)`).
    static func newest(_ rows: [Row]) -> Row? {
        rows.max(by: { $0.fetchedAt < $1.fetchedAt })
    }

    /// Dekodiert die jüngste Zeile **einmal** und baut den Index.
    static func stored(_ newest: Row?) -> Stored {
        guard let newest else { return .none }
        guard newest.payloadVersion == CachedSeriesEpisodeList.currentPayloadVersion,
              let list = try? JSONDecoder().decode(SeriesEpisodeListPayload.self, from: newest.payload)
        else { return .unreadable }
        var hits: [Int: [Hit]] = [:]
        for season in list.seasons {
            for item in season.episodes {
                guard let id = item.id else { continue }
                hits[id, default: []].append(Hit(season: item.season ?? season.number, number: item.episodeNum))
            }
        }
        return .list(Index(hits: hits))
    }

    static func verdict(_ stored: Stored, episodeStreamID: String, episode: TitleEpisode) -> Verdict {
        switch stored {
        case .none:
            return .absent
        case .unreadable:
            return .contradicts
        case .list(let index):
            guard let episodeID = Int(episodeStreamID) else { return .contradicts }
            let hits = index.hits[episodeID] ?? []
            guard hits.count == 1, let hit = hits.first else { return .contradicts }
            return hit.season == episode.season && hit.number == episode.number ? .confirms : .contradicts
        }
    }

    static func allows(_ verdict: Verdict, policy: Policy) -> Bool {
        switch (verdict, policy) {
        case (.confirms, _): true
        case (.absent, .absentCounts): true
        case (.absent, .confirmedOnly), (.contradicts, _): false
        }
    }
}
