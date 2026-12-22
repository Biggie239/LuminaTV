import CoreGraphics

/// Was ein Tipp auf die Bühne auslöst.
public enum CoverflowTapTarget: Sendable, Equatable {
    /// Die aktive Karte in der Mitte — öffnet die Detailseite.
    case openDetails
    /// Eine Nachbarkarte — springt dorthin und startet die Standzeit neu.
    case jump(slideIndex: Int)
    /// Freie Fläche neben den Karten.
    case none
}

/// **Welche Karte unter dem Finger liegt** (B-800, Plan Abschnitt 6).
///
/// Die Karten sind um die Hochachse gedreht. Ob SwiftUI Treffer auf 3D-gedrehten Ansichten exakt in
/// der projizierten Geometrie prüft, ist nicht belegt — ein Tipp neben der sichtbaren Kante wäre ein
/// Fehler, den erst das Gerät zeigt. Deshalb entscheidet die x-Position im Bühnenrahmen, nicht das
/// Hit-Testing der einzelnen Karte.
///
/// **Die Reihenfolge der Prüfung ist die Stapelreihenfolge.** Nachbarkarten überlappen die äußeren,
/// die aktive überlappt beide. Wer von innen nach außen prüft, trifft immer die Karte, die an dieser
/// Stelle auch obenauf liegt.
public enum CoverflowTapZone {
    /// Bestimmt die getroffene Karte aus der x-Position innerhalb des Bühnenrahmens.
    ///
    /// Die Trefferfläche ist die **skalierte, ungedrehte** Kartenbreite. Sie ist damit etwas breiter
    /// als die perspektivisch verkürzte Karte — bewusst: Eine zu knappe Fläche kostet den Nutzer
    /// einen Tipp, eine leicht großzügige trifft im Zweifel die Karte, die dort ohnehin obenauf liegt.
    public static func target(
        atX x: CGFloat,
        stageWidth: CGFloat,
        slots: [CoverflowSlot],
        metrics: CoverflowStageMetrics
    ) -> CoverflowTapTarget {
        guard stageWidth > 0 else { return .none }
        let center = stageWidth / 2

        let stacked = slots
            .filter(\.isVisible)
            .sorted { abs($0.slot) < abs($1.slot) }

        for slot in stacked {
            let cardCenter = center + slot.xOffset
            let halfWidth = metrics.cardWidth * slot.scale / 2
            guard abs(x - cardCenter) <= halfWidth else { continue }
            return slot.slot == 0 ? .openDetails : .jump(slideIndex: slot.slideIndex)
        }
        return .none
    }
}
