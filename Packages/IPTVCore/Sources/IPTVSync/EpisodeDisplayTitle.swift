import Foundation
import IPTVModels

/// Zentraler Episoden-Anzeigetitel (B-492): „Serie — Episode" nur, wenn der Episodentitel
/// den Seriennamen noch nicht führt — sonst verdoppelt sich der Name in Weiterschauen,
/// Player und Snapshot.
public enum EpisodeDisplayTitle {
    /// Baut den Anzeigetitel für eine Episode aus Serien- und Episodentitel.
    public static func compose(seriesTitle: String, episodeTitle: String) -> String {
        let series = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let episode = episodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !episode.isEmpty else { return series }
        guard !series.isEmpty else { return episode }

        if episodeAlreadyLeadsWithSeriesTitle(series, episode) {
            return episode
        }
        return "\(series) — \(episode)"
    }

    /// Zeigt einen gespeicherten Snapshot-Titel; repariert alte Duplikate aus vor B-492.
    public static func display(storedDisplayTitle: String, seriesTitle: String?) -> String {
        guard let series = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !series.isEmpty else {
            return storedDisplayTitle
        }
        let stored = storedDisplayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let composedPrefix = "\(series) — "
        if stored.count >= composedPrefix.count,
           stored.prefix(series.count).compare(
               series, options: [.caseInsensitive, .diacriticInsensitive]
           ) == .orderedSame,
           stored.dropFirst(series.count).hasPrefix(" — ") {
            let episodePart = String(stored.dropFirst(composedPrefix.count))
            return compose(seriesTitle: series, episodeTitle: episodePart)
        }
        return compose(seriesTitle: series, episodeTitle: stored)
    }

    /// Der kurze Titel einer Download-Zeile: bei Folgen nur der **Serienname** gekürzt
    /// (`TitleSanitizer.displayTitle`), der Folgenteil bleibt stehen.
    ///
    /// Die Kürzung endet hinter einem eingebetteten Klammer-Jahr (B-760). Auf den ganzen
    /// gespeicherten Titel angewandt, fiel bei „Lanterns (2026) — Folge 3" der Folgenteil weg, und
    /// jede Zeile einer Serie hieß gleich (iPad-Befund 2026-11-06). Führt der Folgentitel den
    /// Seriennamen selbst („Serie - S01E02 - …"), bleibt er ungekürzt — die Kürzung würde dort
    /// genauso alles hinter dem Jahr abschneiden.
    public static func downloadRowTitle(storedDisplayTitle: String, seriesTitle: String?) -> String {
        guard let series = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !series.isEmpty else {
            return TitleSanitizer.displayTitle(storedDisplayTitle)
        }
        let shown = display(storedDisplayTitle: storedDisplayTitle, seriesTitle: series)
        let composedPrefix = "\(series) — "
        guard shown.hasPrefix(composedPrefix) else { return shown }
        return "\(TitleSanitizer.displayTitle(series)) — \(shown.dropFirst(composedPrefix.count))"
    }

    /// Der Titel einer Folgenkarte in „Weiterschauen“ (B-996): Der **Serienname** schrumpft auf den
    /// Kurztitel (`TitleSanitizer.shortTitle`), der Folgenteil bleibt stehen.
    ///
    /// Auf den ganzen Titel angewandt griff die Bereinigung nicht: In „Lanterns (2026) (US) - S01E05 - …“
    /// stehen Jahr und Region nicht am Ende, sondern vor dem Folgenmarker.
    public static func continueCardTitle(storedDisplayTitle: String, seriesTitle: String?) -> String {
        let shown = display(storedDisplayTitle: storedDisplayTitle, seriesTitle: seriesTitle)
        if let series = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty,
           let seriesEnd = leadingSeriesEnd(series, in: shown) {
            let episodePart = repeatedSeriesRemainder(series, behind: shown[seriesEnd...]) ?? String(shown[seriesEnd...])
            return TitleSanitizer.shortTitle(String(shown[..<seriesEnd])) + episodePart
        }
        guard let marker = SeriesGrouping.episodeMarkerStart(in: shown) else {
            // Weder Serienname noch Marker zeigen, wo der Folgenteil beginnt: Nur Vorsätze fallen, der Rest bleibt.
            return TitleSanitizer.removingLeadingTags(shown)
        }
        let nameEnd = seriesNameEnd(before: marker, in: shown)
        // Beginnt der Titel mit dem Marker, gibt es keinen Seriennamen zu kürzen.
        guard nameEnd > shown.startIndex else { return shown }
        return TitleSanitizer.shortTitle(String(shown[..<nameEnd])) + shown[nameEnd...]
    }

    /// Episodentitel führt bereits mit dem Seriennamen (typisch Provider: „Serie - S01E02 - …“).
    private static func episodeAlreadyLeadsWithSeriesTitle(_ seriesTitle: String, _ episodeTitle: String) -> Bool {
        if leadingSeriesEnd(seriesTitle, in: episodeTitle) != nil { return true }
        guard let end = matchingPrefixEnd(seriesTitle, in: episodeTitle) else { return false }
        return hasSeasonEpisodeMarker(in: String(episodeTitle[end...]))
    }

    /// Das Ende des führenden Seriennamens, wenn dahinter ein Trenner oder nichts mehr steht: die eine Grenze
    /// zwischen Serie und Folge für Zusammensetzung und Kartentitel.
    private static func leadingSeriesEnd(_ seriesTitle: String, in title: String) -> String.Index? {
        guard let end = matchingPrefixEnd(seriesTitle, in: title) else { return nil }
        guard let next = title[end...].first(where: { !$0.isWhitespace }) else { return end }
        let separators: Set<Character> = ["-", "–", "—", ":", "|", "·"]
        return separators.contains(next) ? end : nil
    }

    /// `compose` setzt den Seriennamen auch vor Folgentitel, die ihn in anderer Schreibweise schon tragen
    /// („Serie (2026) — DE | Serie (2026) - S01E05“). Liefert dann den Text hinter der Wiederholung, sonst `nil`.
    ///
    /// Anbieter-Vorsätze zählen beim Vergleich nicht. Eine Wiederholung ist nur eindeutig, wenn hinter dem Namen ein
    /// Trenner steht, der Name mit einer Klammer endet oder der Text vor dem Folgenmarker denselben Kurztitel hat.
    /// Sonst kann es der Name der Folge sein („Dark — Dark Matters“, „Dark — Dark Teil 2,0“).
    private static func repeatedSeriesRemainder(_ series: String, behind rest: Substring) -> String? {
        let joiner = " — "
        guard rest.hasPrefix(joiner) else { return nil }
        let episode = TitleSanitizer.removingLeadingTags(String(rest.dropFirst(joiner.count)))
        let name = TitleSanitizer.removingLeadingTags(series)
        if let end = leadingSeriesEnd(name, in: episode) { return String(episode[end...]) }
        if name.hasSuffix(")") || name.hasSuffix("]"),
           let end = matchingPrefixEnd(name, in: episode), episode[end...].first?.isWhitespace == true {
            return String(episode[end...])
        }
        guard let marker = SeriesGrouping.episodeMarkerStart(in: episode) else { return nil }
        let end = seriesNameEnd(before: marker, in: episode)
        let repeated = TitleSanitizer.shortTitle(String(episode[..<end]))
        let isSame = repeated.compare(
            TitleSanitizer.shortTitle(name), options: [.caseInsensitive, .diacriticInsensitive]
        ) == .orderedSame
        return isSame ? String(episode[end...]) : nil
    }

    /// Das Ende des Seriennamens vor einem Folgenmarker, ohne die Trenner dazwischen.
    private static func seriesNameEnd(before marker: String.Index, in title: String) -> String.Index {
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—:|·"))
        var end = marker
        while end > title.startIndex {
            let previous = title.index(before: end)
            guard title[previous].unicodeScalars.allSatisfy(separators.contains) else { break }
            end = previous
        }
        return end
    }

    private static func matchingPrefixEnd(_ seriesTitle: String, in title: String) -> String.Index? {
        guard let end = title.index(title.startIndex, offsetBy: seriesTitle.count, limitedBy: title.endIndex),
              title[..<end].compare(seriesTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        else { return nil }
        return end
    }

    private static func hasSeasonEpisodeMarker(in text: String) -> Bool {
        text.firstMatch(of: /[Ss]\d{1,2}[Ee]\d{1,3}/) != nil
    }
}
