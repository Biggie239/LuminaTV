import Foundation

/// Blendet Provider-Promo-Platzhalter aus Katalog, Entdecken und Bühne aus.
/// Typisches Muster: „#### ab 2026 ####" — viele Hash-Zeichen statt eines echten Titels.
public enum ChannelTitleFilter {
    /// Mindestens so viele `#`-Zeichen machen einen Titel zum Promo-Platzhalter.
    public static let minimumHashMarkerCount = 4

    public static func isPromoPlaceholder(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let hashCount = trimmed.unicodeScalars.filter { $0 == "#" }.count
        return hashCount >= minimumHashMarkerCount
    }

    public static func visibleTitles(in titles: [String]) -> [String] {
        titles.filter { !isPromoPlaceholder($0) }
    }

    public static func isVisibleChannelTitle(_ title: String) -> Bool {
        !isPromoPlaceholder(title)
    }

    /// Eine Katalogseite auf die sichtbaren Zeilen reduzieren — **mit ihren ursprünglichen
    /// Positionen** (B-607).
    ///
    /// **Warum die Positionen mitlaufen müssen.** Die Senderlisten paginieren über einen
    /// `offset` in den ROHEN Katalog, und der Live-Zap-Kontext (`LiveZapContext.startIndex`)
    /// ist ebenfalls ein roher Katalog-Index: Der Zap-Controller fragt damit ein Fenster per
    /// `offset` neu ab — und bekommt ungefilterte Zeilen zurück. Würde man einfach die
    /// gefilterte Position durchreichen, zentrierte das Zapping auf den falschen Sender, sobald
    /// in der Gruppe auch nur ein Promo-Eintrag steht.
    ///
    /// - Parameters:
    ///   - page: die rohe Seite in Katalogreihenfolge
    ///   - pageOffset: der Katalog-Offset, an dem diese Seite beginnt
    ///   - title: liest den Titel aus einem Element (die Modelle hier kennen den Snapshot-Typ nicht)
    /// - Returns: sichtbare Elemente und je Element seine rohe Katalogposition.
    public static func visiblePage<Element>(
        _ page: [Element], pageOffset: Int, title: (Element) -> String
    ) -> (elements: [Element], rawOffsets: [Int]) {
        visiblePage(page, pageOffset: pageOffset) { isVisibleChannelTitle(title($0)) }
    }

    /// Dieselbe Reduktion mit einer frei wählbaren Sichtbarkeitsregel (B-876: Platzhalter **und**
    /// gesperrte Sender). Die rohen Positionen laufen unverändert mit, die Zählung bleibt roh.
    public static func visiblePage<Element>(
        _ page: [Element], pageOffset: Int, isVisible: (Element) -> Bool
    ) -> (elements: [Element], rawOffsets: [Int]) {
        var elements: [Element] = []
        var rawOffsets: [Int] = []
        elements.reserveCapacity(page.count)
        rawOffsets.reserveCapacity(page.count)
        for (index, element) in page.enumerated() where isVisible(element) {
            elements.append(element)
            rawOffsets.append(pageOffset + index)
        }
        return (elements, rawOffsets)
    }
}
