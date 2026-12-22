import SwiftUI
import IPTVDesignSystem

/// **Die A–Z-Sprungleiste auf iOS und iPadOS** (B-745) — schmale Spalte am rechten Rand des
/// Poster-Rasters, bedient per Tippen ODER Entlangziehen wie der Index in Kontakte und Musik
/// (Nutzerentscheid 2026-08-27).
///
/// Die tvOS-Fassung (`TVAlphabetJumpRail`) bleibt bewusst getrennt: Dort ist jeder Buchstabe ein
/// fokussierbarer Knopf, den die Fernbedienung ansteuert. Hier gibt es keinen Fokus, sondern einen
/// Finger, der über die ganze Spalte fährt — zwei verschiedene Bedienmodelle, eine gemeinsame
/// Rechnung darunter (`AlphabetJumpIndex`, `JumpWindowPlan`).
///
/// **Warum der Sprung gebremst wird.** Beim Entlangziehen berührt der Finger in einer halben
/// Sekunde ein Dutzend Buchstaben. Jeder Sprung setzt das geladene Fenster zurück und holt zwei
/// Katalogseiten — ungebremst wären das ein Dutzend Fensterwechsel für eine einzige Geste. Der
/// `.task(id:)` unten ist die Bremse: Jede Auswahl startet ihn neu und bricht die vorherige ab,
/// sodass nur der Buchstabe springt, auf dem der Finger tatsächlich zur Ruhe kommt. Für ein
/// einzelnes Tippen kostet das 120 Millisekunden, die niemand bemerkt.
///
/// **Was dabei als neue Auswahl gilt, steht NICHT hier**, sondern in `JumpRailSelectionRule` —
/// samt Test. Die erste Fassung entschied das inline und lag falsch: Ein zweites Tippen auf
/// denselben Buchstaben blieb wirkungslos, obwohl der Kommentar daneben das Gegenteil behauptete.
///
/// **Barrierefreiheit** (Nutzerentscheid „wie das System es macht"): Bei den
/// Barrierefreiheits-Schriftgrößen erscheint die Leiste gar nicht erst — darüber entscheidet der
/// Aufrufer über `AlphabetJumpRailVisibility`. Für VoiceOver ist die ganze Spalte EIN
/// einstellbares Element mit Auf-/Ab-Geste, nicht 27 einzelne Ziele; 27 Wisch-Stopps hintereinander
/// wären in der Praxis unbenutzbar.
struct AlphabetJumpRail: View {
    let letters: [AlphabetJumpIndex.Letter]
    /// Maße der Leiste (B-898 R7c): Sie sitzt in der Randspalte des Rasters, nicht in einer eigenen Randspur.
    let metrics: AlphabetRailMetrics
    let onJump: (AlphabetJumpIndex.Letter) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var selection: JumpRailSelection?
    /// Läuft gerade eine Berührung? Genau diese Angabe fehlte in der ersten Fassung — ohne sie
    /// war ein zweites Tippen auf denselben Buchstaben nicht von einem Fingerzucken innerhalb
    /// derselben Ziehbewegung zu unterscheiden (s. `JumpRailSelectionRule`).
    @State private var isTouching = false

    private var railHeight: CGFloat { metrics.height(letterCount: letters.count) }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters, id: \.symbol) { letter in
                Text(letter.symbol)
                    // raster-ausnahme: feste Schrift nach Vorbild des System-Index (`AlphabetRailMetrics`)
                    .font(.system(size: metrics.fontSize, weight: .semibold))
                    .frame(width: metrics.width, height: metrics.rowHeight)
                    .foregroundStyle(color(for: letter))
                    .background { selectionRing(for: letter) }
            }
        }
        .frame(width: metrics.width, height: railHeight)
        .background(background)
        .contentShape(.rect)
        .gesture(dragGesture)
        // Rückmeldung wie beim System-Index: ein feiner Impuls je gewechseltem Buchstaben.
        .sensoryFeedback(.selection, trigger: selection)
        .task(id: selection) { await jumpAfterSettling() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Index"))
        .accessibilityValue(Text(selection?.symbol ?? letters.first?.symbol ?? ""))
        .accessibilityHint(Text("Zum Buchstaben springen"))
        .accessibilityAdjustableAction(adjust)
    }

    /// B-845: Mit „Transparenz reduzieren" oder „Erhöhter Kontrast" deckend. Die Tönung passt sich
    /// nicht selbst an, und unter der Spalte läuft das Poster-Raster durch.
    private var background: some View {
        let isOpaque = reduceTransparency || colorSchemeContrast == .increased
        return RoundedRectangle(cornerRadius: metrics.width / 2)
            .fill(DesignTokens.background(for: colorScheme).opacity(isOpaque ? 1 : 0.85))
    }

    private func isSelected(_ letter: AlphabetJumpIndex.Letter) -> Bool {
        letter.symbol == selection?.symbol
    }

    private func color(for letter: AlphabetJumpIndex.Letter) -> Color {
        isSelected(letter)
            ? DesignTokens.accent(for: colorScheme)
            : DesignTokens.secondaryText(for: colorScheme)
    }

    /// B-845: Mit „Ohne Farbe unterscheiden" trägt der gewählte Buchstabe einen Ring, sonst hinge
    /// die Auswahl allein an der Farbe.
    @ViewBuilder
    private func selectionRing(for letter: AlphabetJumpIndex.Letter) -> some View {
        if differentiateWithoutColor, isSelected(letter) {
            Circle()
                .strokeBorder(DesignTokens.accent(for: colorScheme), lineWidth: 1)
                .frame(width: metrics.rowHeight, height: metrics.rowHeight)
        }
    }

    /// Tippen und Ziehen sind DIESELBE Geste: `minimumDistance: 0` lässt eine Berührung ohne
    /// Bewegung bereits als Änderung durch, die Position bestimmt den Buchstaben.
    ///
    /// `isTouching` merkt sich nur, ob das erste Ereignis einer Berührung schon durch ist. Alles
    /// Weitere entscheidet `JumpRailSelectionRule` — dort ist die Regel auch geprüft.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let beginntGeste = !isTouching
                isTouching = true
                select(at: value.location.y, startsNewGesture: beginntGeste)
            }
            .onEnded { value in
                select(at: value.location.y, startsNewGesture: !isTouching)
                isTouching = false
            }
    }

    private func select(at y: CGFloat, startsNewGesture: Bool) {
        guard !letters.isEmpty else { return }
        let index = metrics.letterIndex(atY: y, letterCount: letters.count)
        guard let next = JumpRailSelectionRule.next(
            after: selection, symbol: letters[index].symbol, startsNewGesture: startsNewGesture
        ) else { return }
        selection = next
    }

    /// Die Bremse — Begründung in der Typ-Doku. `.task(id:)` bricht bei jeder neuen Berührung ab,
    /// sodass nur der zur Ruhe gekommene Buchstabe wirklich springt.
    private func jumpAfterSettling() async {
        guard let symbol = selection?.symbol,
              let letter = letters.first(where: { $0.symbol == symbol }) else { return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        onJump(letter)
    }

    /// VoiceOver-Auf/Ab: einen Buchstaben weiter, dann springen. Jeder Schritt gilt als eigene
    /// Geste — sonst bliebe ein Hin und Her zwischen zwei Buchstaben nach dem ersten Mal stumm.
    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        guard !letters.isEmpty else { return }
        let current = letters.firstIndex { $0.symbol == selection?.symbol } ?? 0
        let next = direction == .increment ? current + 1 : current - 1
        guard letters.indices.contains(next) else { return }
        selection = JumpRailSelectionRule.next(
            after: selection, symbol: letters[next].symbol, startsNewGesture: true
        )
    }
}
