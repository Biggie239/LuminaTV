import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, BL-P): **Parität** der reinen Belegregel mit dem echten Schreiber. Dieselbe Vektortabelle
/// läuft durch `WatchProgressRepository.record` (Behauptung mit Elternserie, unter Test-Gate) und durch
/// `EpisodeListEvidence`. Je Vektor gilt: Der Schreiber stempelt genau dann, wenn die Regel mit der Schreiberpolitik
/// (`.absentCounts`) erlaubt. Die Suite hängt unter `WatchProgressTitleStamp` (serialisiert), weil sie dieselbe Bühne nutzt.
extension WatchProgressTitleStamp {
    @Suite struct BelegregelParitaet: StampTestBed {
        private func writerStamps(_ vector: EvidenceVector) async throws -> Bool {
            let world = try xtreamWorld()
            let now = Date()
            for stored in vector.stored {
                try storeList(
                    world, json: stored.json, version: stored.version, fetchedAt: now.addingTimeInterval(-stored.age)
                )
            }
            let id = vector.streamID
            try await play(world, id, .series, claim: claim(episode: id, parent: "P1", season: 2, number: 3, in: world))
            // Der Fortschritt wird immer gespeichert; gestempelt ist, wenn die Zeile die Kennung der Bühne trägt.
            #expect(try position(world, id) == 100, "\(vector.id): der Fortschritt wird in jedem Fall gespeichert")
            return try fields(world, id).key == world.key
        }

        private func ruleAllows(_ vector: EvidenceVector) -> (verdict: EpisodeListEvidence.Verdict, allowed: Bool) {
            let now = Date()
            let rows = vector.stored.map {
                EpisodeListEvidence.Row(fetchedAt: now.addingTimeInterval(-$0.age), payloadVersion: $0.version, payload: Data($0.json.utf8))
            }
            let stored = EpisodeListEvidence.stored(EpisodeListEvidence.newest(rows))
            let verdict = EpisodeListEvidence.verdict(stored, episodeStreamID: vector.streamID, episode: EvidenceVector.claimedEpisode)
            return (verdict, EpisodeListEvidence.allows(verdict, policy: .absentCounts))
        }

        @Test(arguments: EvidenceVector.all)
        func blPSchreiberUndRegelGebenJeVektorDasselbeUrteil(_ vector: EvidenceVector) async throws {
            let rule = ruleAllows(vector)
            #expect(rule.verdict == vector.expected, "\(vector.id): erwartetes Urteil der Regel")
            let stamped = try await writerStamps(vector)
            #expect(stamped == rule.allowed, "\(vector.id): Schreiber stempelt \(stamped), Regel erlaubt \(rule.allowed)")
        }
    }
}
