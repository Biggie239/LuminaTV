import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// Die Vektortabelle der Belegregel (B-908 P5d-1, Plan §29.29.4 BL1 bis BL12 und BL-P). Dieselben Vektoren laufen durch
/// die reine Regel (`EpisodeListEvidenceTests`) und durch den echten Schreiber (`EpisodeListEvidenceParityTests`).
/// Behauptet wird immer die Folge Staffel 2, Nummer 3 mit der Stream-Kennung des Vektors.
struct EvidenceVector: Sendable, CustomTestStringConvertible {
    struct Stored: Sendable {
        let json: String
        let version: Int
        /// Sekunden vor „jetzt“: größer heißt älter.
        let age: TimeInterval
    }

    let id: String
    let streamID: String
    let stored: [Stored]
    let expected: EpisodeListEvidence.Verdict

    var testDescription: String { id }

    static let claimedEpisode = TitleEpisode(season: 2, number: 3)

    private static func list(_ items: String, season: Int = 2) -> String {
        #"{"seasons":[{"number":\#(season),"episodes":[\#(items)]}]}"#
    }

    private static func single(_ json: String, version: Int = CachedSeriesEpisodeList.currentPayloadVersion, age: TimeInterval = 0) -> [Stored] {
        [Stored(json: json, version: version, age: age)]
    }

    private static let confirming = list(#"{"id":501,"episodeNum":3,"season":2}"#)
    private static let contradicting = list(#"{"id":501,"episodeNum":4,"season":2}"#)

    static let all: [EvidenceVector] = [
        EvidenceVector(id: "BL1 keine Liste", streamID: "501", stored: [], expected: .absent),
        EvidenceVector(id: "BL2a nicht lesbar", streamID: "501", stored: single("{kaputt"), expected: .contradicts),
        EvidenceVector(
            id: "BL2b fremde Nutzlast-Version", streamID: "501", stored: single(confirming, version: 2), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL2c Nutzlast mit beschädigtem Nebenfeld (Folgentitel als Zahl)", streamID: "501",
            stored: single(list(#"{"id":501,"episodeNum":3,"season":2,"title":7}"#)), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL3 Folge fehlt in der Liste", streamID: "501",
            stored: single(list(#"{"id":999,"episodeNum":3,"season":2}"#)), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL3b Folge ohne Kennung in der Liste", streamID: "501",
            stored: single(list(#"{"episodeNum":3,"season":2}"#)), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL3c leere Staffelliste", streamID: "501", stored: single(#"{"seasons":[]}"#), expected: .contradicts
        ),
        EvidenceVector(id: "BL4a andere Nummer", streamID: "501", stored: single(contradicting), expected: .contradicts),
        EvidenceVector(
            id: "BL4b andere Staffel an der Folge", streamID: "501",
            stored: single(list(#"{"id":501,"episodeNum":3,"season":3}"#)), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL4c Folge ohne Nummer", streamID: "501",
            stored: single(list(#"{"id":501,"season":2}"#)), expected: .contradicts
        ),
        EvidenceVector(
            id: "BL5a Folgen-Kennung doppelt in einem Block", streamID: "501",
            stored: single(list(#"{"id":501,"episodeNum":3,"season":2},{"id":501,"episodeNum":3,"season":2}"#)),
            expected: .contradicts
        ),
        EvidenceVector(
            id: "BL5b Folgen-Kennung in zwei Staffelblöcken", streamID: "501",
            stored: single(
                #"{"seasons":[{"number":2,"episodes":[{"id":501,"episodeNum":3,"season":2}]},"#
                    + #"{"number":4,"episodes":[{"id":501,"episodeNum":3,"season":2}]}]}"#
            ),
            expected: .contradicts
        ),
        EvidenceVector(id: "BL6 gleiche Nummern", streamID: "501", stored: single(confirming), expected: .confirms),
        EvidenceVector(
            id: "BL7 nicht numerische Kennung bei vorhandener Liste", streamID: "abc", stored: single(confirming),
            expected: .contradicts
        ),
        EvidenceVector(
            id: "BL8a Staffel aus dem Staffelblock", streamID: "501",
            stored: single(list(#"{"id":501,"episodeNum":3}"#)), expected: .confirms
        ),
        EvidenceVector(
            id: "BL8b Staffel der Folge schlägt den Block", streamID: "501",
            stored: single(list(#"{"id":501,"episodeNum":3,"season":2}"#, season: 9)), expected: .confirms
        ),
        EvidenceVector(
            id: "BL11 keine Liste und nicht numerische Kennung", streamID: "abc", stored: [], expected: .absent
        ),
        EvidenceVector(
            id: "BL12a jüngste widerspricht, ältere bestätigt", streamID: "501",
            stored: [Stored(json: contradicting, version: 1, age: 0), Stored(json: confirming, version: 1, age: 90 * 86_400)],
            expected: .contradicts
        ),
        EvidenceVector(
            id: "BL12b jüngste bestätigt, ältere widerspricht", streamID: "501",
            stored: [Stored(json: confirming, version: 1, age: 0), Stored(json: contradicting, version: 1, age: 90 * 86_400)],
            expected: .confirms
        ),
        EvidenceVector(
            id: "BL12c mehrere widersprüchliche Listen", streamID: "501",
            stored: [
                Stored(json: contradicting, version: 1, age: 0), Stored(json: "{kaputt", version: 1, age: 10),
                Stored(json: confirming, version: 2, age: 20)
            ],
            expected: .contradicts
        ),
        EvidenceVector(
            id: "BL12d alte widersprechende Liste allein", streamID: "501",
            stored: single(contradicting, age: 90 * 86_400), expected: .contradicts
        )
    ]
}
