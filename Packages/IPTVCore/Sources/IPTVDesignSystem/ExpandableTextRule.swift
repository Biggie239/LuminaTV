import CoreGraphics

/// Regeln des aufklappbaren Beschreibungstextes (B-898 R5b, Plan R5 3.1 und Fassung 2, Punkt 11) als
/// reine Funktionen — die Ansicht (`ExpandableText` in der App) misst nur und fragt hier nach.
///
/// **„mehr“ erscheint nur bei echtem Überlauf:** Der volle Text ist höher als derselbe Text auf die
/// Zeilengrenze geklemmt. Bei einem Text, der ohnehin passt, wäre der Knopf eine Einladung, die ins
/// Leere führt (B-628).
public enum ExpandableTextRule {
    /// Höchste Zeilenzahl der Werkbeschreibung (Film, Serie) im geschlossenen Zustand.
    public static let descriptionLineLimit = 4

    /// Rundungsrauschen der Messung in pt: Ein Unterschied bis hierhin ist kein Überlauf.
    public static let truncationTolerance: CGFloat = 1 // raster-ausnahme: Messrauschen der Höhenmessung, kein Layoutmaß

    /// Ist der Text abgeschnitten? Volle Höhe gegen die Höhe der geklemmten Fassung — beide am selben
    /// Platz und in derselben Schrift gemessen.
    public static func isTruncated(fullHeight: CGFloat, clampedHeight: CGFloat) -> Bool {
        fullHeight > clampedHeight + truncationTolerance
    }

    /// Zeilengrenze des sichtbaren Textes; `nil` heißt unbegrenzt: geschlossen die Zeilengrenze (mindestens
    /// eine), geöffnet keine. „mehr“ öffnet den Text dort, wo er steht.
    public static func visibleLineLimit(lineLimit: Int, isExpanded: Bool) -> Int? {
        isExpanded ? nil : max(lineLimit, 1)
    }

    /// Steht der Knopf („mehr“, nach dem Öffnen „weniger“)?
    ///
    /// - `allowsCollapse`: Der Aufrufer bietet „weniger“ an (Folgenzeile); ohne das verschwindet der
    ///   Knopf nach dem Öffnen (Beschreibung).
    public static func showsToggle(isTruncated: Bool, isExpanded: Bool, allowsCollapse: Bool) -> Bool {
        isExpanded ? allowsCollapse : isTruncated
    }
}
