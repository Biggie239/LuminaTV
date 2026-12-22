import Foundation

/// Erkennt Erwachsenen-Kategorien. Verbraucher sind heute die **Vorauswahl** der Startkategorie
/// (`DiscoverGroupSelectionResolver.largestGroup`) und der **Suchfilter** aus B-838
/// (`CatalogSearcher`, Schalter „Erwachsenen-Kategorien in der Suche ausblenden"); die
/// Jugendschutz-PIN (B-876) soll dieselbe Erkennung nutzen. Die Erkennung selbst blendet nichts
/// aus und sperrt nichts — sie sagt nur „sieht nach Erwachsenen-Kategorie aus".
///
/// Zwei Signale, eines genügt:
///
/// 1. **Das Kennzeichen des Anbieters** (Xtream `is_adult` bei Filmen, Live und Serien), sobald es
///    die Mehrheit der Gruppe trägt. Die Mehrheit ist Absicht: Ein einzelner markierter Titel in
///    einer gewöhnlichen Filmkategorie kam beim Testanbieter vor und darf sie nicht umfärben.
/// 2. **Der Gruppenname**, als Negativliste. Er ist der einzige Schutz für M3U-Quellen und für
///    Bestände, deren Gruppenzeilen das Kennzeichen noch nicht kennen.
///
/// Ein Fehlgriff der Namensliste trifft eine harmlose Kategorie: Sie fehlt dann in der Suche und
/// wird bei der Vorauswahl übersprungen. Deshalb ist die Liste konservativ.
public enum AdultGroupClassifier {
    public static func isAdult(_ group: ChannelGroupSummary) -> Bool {
        if group.channelCount > 0, group.adultChannelCount * 2 > group.channelCount { return true }
        return isAdultTitle(group.groupTitle)
    }

    /// Ganze Wörter und feste Wendungen statt Teilzeichenketten — „sex" träfe sonst „Essex".
    /// „adult" allein steht bewusst nicht in der Liste: „Young Adult" ist eine gewöhnliche
    /// Kategorie. Dasselbe gilt für die fremdsprachigen Entsprechungen („Jeunes Adultes",
    /// „Giovani Adulti", „Jóvenes Adultos", „Adultos Mayores" = Senioren): `neutralPhrases` nimmt
    /// sie vorab aus dem Namen heraus.
    static func isAdultTitle(_ title: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
        if folded.contains("18+") || folded.contains("+18") || folded.contains(adultEmoji) { return true }
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var joined = " " + words.joined(separator: " ") + " "
        for phrase in neutralPhrases {
            joined = joined.replacingOccurrences(of: " " + phrase + " ", with: " ")
        }
        let remaining = joined.split(separator: " ").map(String.init)
        if remaining.contains(where: adultWords.contains) { return true }
        return adultPhrases.contains { joined.contains(" " + $0 + " ") }
    }

    /// „🔞" (U+1F51E) steht als Zeichen im Namen und ist kein Wort — daher als Teilzeichenkette.
    private static let adultEmoji = "\u{1F51E}"

    private static let adultWords: Set<String> = [
        "xxx", "adults", "porn", "porno", "pornos", "erotik", "erotic", "erotica", "hentai",
        "sex", "fsk18", "ab18",
        // B-876 PR 3: eindeutige Wörter anderer Sprachen und das Kürzel „NSFW".
        "nsfw", "adultos", "adulti", "adultes"
    ]

    private static let adultPhrases = [
        "adult only", "adult movies", "adult vod", "adult content",
        "fur erwachsene", "erwachsenenfilme", "fsk 18", "ab 18"
    ]

    /// Gewöhnliche Kategorien, die ein Erwachsenen-Wort enthalten (Jugendliteratur, Senioren).
    private static let neutralPhrases = [
        "young adults", "jeunes adultes", "jovenes adultos", "giovani adulti", "adultos mayores"
    ]
}
