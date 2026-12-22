import Foundation

extension TitleLedger {
    /// **Der Titelstand je Folge** (B-908 P5d, Plan §29.29.2 A, Befund F10): Die Streams werden **einmal** nach ihrem
    /// eindeutigen Paar (Staffel, Folge) gruppiert, danach läuft je Gruppe die bestehende K4-Rechnung
    /// (`evaluate(streams:episode:isMember:)`). Eine zweite Vorrangregel gibt es nicht — der Gewinner je Paar ist der
    /// `authoritative`-Stand von `evaluate`.
    ///
    /// Die Zurechnung (`isMember`) wird je Stream **höchstens einmal** gefragt (O(Streams), nicht O(Paare × Streams)).
    /// Streams ohne eindeutiges Paar (`unset`, offen) fallen heraus; Streams mit offener Kennung oder offener Elternserie
    /// erreichen `isMember` nie (wie bei `evaluate`).
    /// - Returns: je Paar die Zeile des jüngsten Standes unter den zugerechneten Streams; Paare ohne Mitglied fehlen.
    static func evaluateEpisodes(
        streams: [TitleLedgerStream], isMember: (TitleLedgerStream, TitleEpisode) -> Bool
    ) -> [TitleEpisode: TitleLedgerRow] {
        var byPair: [TitleEpisode: [TitleLedgerStream]] = [:]
        for stream in streams {
            guard let pair = stream.episode.resolved else { continue }
            byPair[pair, default: []].append(stream)
        }
        var result: [TitleEpisode: TitleLedgerRow] = [:]
        for (pair, group) in byPair {
            let evaluated = evaluate(streams: group, episode: pair) { isMember($0, pair) }
            if let row = evaluated.authoritative { result[pair] = row }
        }
        return result
    }
}
