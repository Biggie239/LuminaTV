import SwiftUI
import IPTVDesignSystem

/// Ein **fokussierbarer Lese-Block** für lange Texte auf der Apple TV (B-789, Gerätebefund
/// 2026-09-04).
///
/// **Warum es ihn gibt.** Auf tvOS bewegt sich ein Scrollbereich nur, wenn der Fokus wandert.
/// Eine Seite aus reinen Textkarten hat nichts, worauf der Fokus landen könnte — sie steht dann
/// fest, und alles unterhalb der ersten Bildschirmhöhe ist unerreichbar. Genau das passierte auf
/// der Seite „Rechtliches" (Nutzungsbedingungen, Datenschutz und Impressum waren nicht zu
/// erreichen) und im Lizenztext (nur der erste Bildschirm lesbar, und die Zurück-Taste verließ
/// die App, weil der Fokus die Seite nie betrat).
///
/// **Warum ein Balken und kein Rahmen.** Die erste Reparatur zog einen Rahmen um jeden Block.
/// Am Fernseher zerteilte das den Fließtext optisch in Kästchen (Nutzerbefund am Screenshot,
/// 2026-09-04). Der schmale Akzentstreifen am linken Rand zeigt dieselbe Information — wo der
/// Fokus steht —, ohne den Textkörper einzurahmen.
///
/// Kein `Button`: Es gibt nichts zu drücken, und ein Knopf, der auf einen Druck nicht reagiert,
/// verspricht eine Aktion, die es nicht gibt (dieselbe Begründung wie bei `TVInfoCard`,
/// Nutzerentscheid 2026-08-18). Bewusst ohne Vergrößerung und Aufhellung — das sind die Signale
/// für „das hier lässt sich auslösen".
struct TVReadingBlock<Content: View>: View {
    let colorScheme: ColorScheme
    /// Nur dort setzen, wo VoiceOver einmalig erklären soll, wie geblättert wird — nicht an
    /// jedem Block, sonst sagt es den Satz drei Dutzend Mal.
    var hint: LocalizedStringKey?
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var istFokussiert: Bool

    /// Breite des Streifens. Schmal genug, um nicht als Fläche zu wirken, breit genug, um aus
    /// Sitzabstand erkennbar zu sein.
    private static var barWidth: CGFloat { 8 }

    var body: some View {
        // Der Hinweis hängt bewusst nur am ersten Block. Ein `accessibilityHint("")` an den
        // übrigen wäre keine fehlende Ansage, sondern eine leere.
        if let hint {
            block.accessibilityHint(Text(hint))
        } else {
            block
        }
    }

    private var block: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Self.barWidth + 20)
            .padding(.trailing, Spacing.s20)
            .padding(.vertical, Spacing.s16)
            .overlay(alignment: .leading) {
                // `accent(for:)` statt `amberSolid`: Der Ton ist je Erscheinungsbild auf Kontrast
                // geprüft (#a04e00 hell, #ffb54d dunkel) — ein scheme-fester Amber verschwände im
                // Hellmodus auf dem cremefarbenen Grund.
                Capsule()
                    .fill(DesignTokens.accent(for: colorScheme))
                    .frame(width: Self.barWidth)
                    .opacity(istFokussiert ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: istFokussiert)
            .focusable()
            .focused($istFokussiert)
            .accessibilityElement(children: .combine)
    }
}
