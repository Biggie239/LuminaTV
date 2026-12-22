import Foundation
@testable import IPTVSync

/// **Fixture der Importmessung** (B-905 PR 3b, Plan §21.8, §21.12): 300.000 Sendungen, einmal nach Sendern
/// gruppiert (der Normalfall eines XMLTV-Feeds) und einmal durchmischt (Pflichtfall: kein Schnellweg im
/// Sammler). Dieselben Sendungen, nur die Reihenfolge ist anders; die Mischung ist fest (gesetzter Anfangswert),
/// damit Basis und 3b exakt dieselben Eingaben sehen.
///
/// **Nutzt nur APIs der Merge-Basis** (`CachedProgrammeDTO`), damit die Datei unverändert auf `release/2.0`
/// und auf dem 3b-Kopf läuft.
enum ImportCostFixture {
    static let channels = 5_000
    static let showsPerChannel = 60
    static var total: Int { channels * showsPerChannel }
    static let base = Date(timeIntervalSince1970: 1_900_000_000)

    static func identifier(_ channel: Int) -> String { String(format: "sender-%05d.de", channel) }

    /// Die Sendungen: je Sender 60 aufeinanderfolgende à 45 Minuten, ab zwei Stunden vor `base`.
    static func programmes(shuffled: Bool) -> [CachedProgrammeDTO] {
        var result: [CachedProgrammeDTO] = []
        result.reserveCapacity(total)
        for channel in 0..<channels {
            let id = identifier(channel)
            for show in 0..<showsPerChannel {
                let start = base.addingTimeInterval(-7_200 + Double(show) * 2_700)
                result.append(CachedProgrammeDTO(
                    channelTvgID: id, title: "Sendung \(show) von Sender \(channel)",
                    desc: "Kurzbeschreibung der Sendung \(show), Folge \(channel % 97).",
                    start: start, stop: start.addingTimeInterval(2_700)
                ))
            }
        }
        guard shuffled else { return result }
        var generator = SplitMix64(seed: 0x905B)
        for index in stride(from: result.count - 1, to: 0, by: -1) {
            result.swapAt(index, Int(generator.next() % UInt64(index + 1)))
        }
        return result
    }
}

/// Kleiner, fester Zufallserzeuger für die Mischung.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
