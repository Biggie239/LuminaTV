import SwiftUI
import IPTVDesignSystem

// Gemeinsamer Rahmen der tvOS-Detailbühnen (Film und Serie, B-841, B-898 R6): der Pfeil „darunter geht es weiter“
// und das Zurückscrollen, wenn der Fokus auf die Knöpfe zurückkehrt. Geteilt mit der Startseiten-Bühne (B-839) sind
// der Pfeil (`TVStageScrollArrow`, Schwelle und Maße), der Fußabstand (`DetailHeaderLayout.tvCaptionBottomInset`) und
// seit B-862 auch der Scroll-Anker (`TVStageScrollAnchor`: Sofort-Sprung gegen das Hochrücken des Systems,
// animierte Rückkehr). Die Haarlinie am Bühnenfuß ist mit R6b entfallen (Plan R6, A1).

// MARK: - Fokus-Signal

private struct TVDetailStageHasFocusKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    /// „Der Fokus liegt irgendwo auf der Detailbühne" (Knopfreihe, „Mehr lesen"). Der Wert gilt,
    /// solange der Fokus im markierten Teilbaum liegt — der Container selbst ist nicht
    /// fokussierbar, deshalb taugt `@FocusState` hier nicht (Muster `heroContainsFocus`).
    var tvDetailStageHasFocus: Bool? {
        get { self[TVDetailStageHasFocusKey.self] }
        set { self[TVDetailStageHasFocusKey.self] = newValue }
    }
}

// MARK: - Rahmen

/// **Rahmen der Detailbühne** (B-841, Nutzerentscheid 2026-10-29; B-898 R6): Die Bühne füllt die ganze
/// Bildschirmhöhe; die Knopfreihe sitzt am Fuß. Dieser Modifier ergänzt zwei Dinge, ohne die Höhe
/// der Bühne anzufassen (alles hängt als Overlay an ihr):
///
/// - **Pfeil** `chevron.down` mittig am Fuß (30 pt semibold, `secondaryText`, blendet beim Scrollen weich aus,
///   bei „Bewegung reduzieren" ohne Animation, für VoiceOver unsichtbar) — **nur, wenn unterhalb der Bühne
///   Inhalt folgt** (`hasContentBelow`); sonst wüsste der Pfeil auf etwas, das es nicht gibt. Die Haarlinie
///   am Bühnenfuß ist entfallen (Plan R6, A1).
/// - **Zurück nach oben:** Kehrt der Fokus aus den Reihen darunter auf die Bühne zurück, scrollt die Seite ganz an
///   den Anfang (Bild wieder da), statt nur bis die Knöpfe gerade sichtbar sind. Die Rückholung gilt von Anfang
///   an: Auch beim Weiterschauen-Einstieg der Serie (B-495) beginnt der Fokus auf der Folge, nicht in der Bühne
///   (`TVSeriesEntry`); die erste Rückkehr in die Bühne scrollt nach oben.
///
/// Muss innerhalb einer `ScrollView` stehen (Pfeil und Scroll-Ziel lesen deren Koordinatenraum).
struct TVDetailStageChrome: ViewModifier {
    let hasContentBelow: Bool

    private static let anchorID = "detail.stage.scrollTop"
    @FocusedValue(\.tvDetailStageHasFocus) private var stageHasFocus
    @State private var isAtTop = true

    func body(content: Content) -> some View {
        content
            // Scroll-Anker (Sofort-Sprung und animierte Rückkehr) ist geteilt mit der Startseite.
            .modifier(TVStageScrollAnchor(
                hasFocus: stageHasFocus == true,
                anchorID: Self.anchorID,
                isAtTop: $isAtTop
            ))
            .focusedValue(\.tvDetailStageHasFocus, true)
            .overlay(alignment: .bottom) { scrollHint }
    }

    private var scrollHint: some View {
        TVStageScrollArrow(isVisible: hasContentBelow && isAtTop, isAtTop: isAtTop)
            .environment(\.colorScheme, HomeStageMetrics.stageScheme)
    }
}
