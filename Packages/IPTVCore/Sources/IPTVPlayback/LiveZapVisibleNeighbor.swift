/// Promo-sichere Nachbar-Suche innerhalb eines bereits geladenen Fensters (B-562).
///
/// Die Session lädt Seiten nach, wenn der nächste echte Sender hinter dem Rand liegt. Hinweise
/// im Banner dürfen das nicht: sie zeigen nur, was schon da ist, und überspringen Platzhalter.
public enum LiveZapVisibleNeighbor {
    public static func element<Element: Sendable & Equatable>(
        in window: LiveZapWindow<Element>,
        direction: LiveZapWindow<Element>.Direction,
        isVisible: (Element) -> Bool
    ) -> Element? {
        var index = window.currentIndex
        while true {
            switch direction {
            case .previous: index -= 1
            case .next: index += 1
            }
            guard window.contains(absoluteIndex: index) else { return nil }
            let element = window.elements[index - window.offset]
            if isVisible(element) { return element }
        }
    }
}
