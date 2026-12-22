import IPTVDesignSystem

#if os(tvOS)
/// Apple TV (B-898 R6b): Was beide Serien-Screens (Xtream, M3U) dem Kopf für ihre Detail-Bühne (`TVSeriesDetailLayout`)
/// hinzufügen. Eine Stelle für beide Quellen (Muster `MovieDetailScreen+TV`).
extension DetailHeadReveal.Frame {
    /// Meta-Zeile: Jahr, Staffelzahl, Laufzeit, FSK-Abzeichen, Genre. Die Staffelzahl steht vorformatiert im
    /// Staffelfeld (`DetailMetaRow.Content.seasonsText`) und entfällt in der Wegfall-Reihenfolge nie. Ein gehaltener Kopf
    /// zeigt auch sie noch nicht: Die Zeile erscheint vollständig.
    func tvMeta(seasonCount: Int?) -> DetailMetaRow.Content {
        guard !isHeld else { return DetailMetaRow.Content() }
        var meta = content.meta
        meta.seasonsText = seasonCount.map { CountedText.seasons($0) }
        return meta
    }
}
#endif
