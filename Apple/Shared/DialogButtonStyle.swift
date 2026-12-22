import SwiftUI
import IPTVDesignSystem

// Der **eine** Dialogknopf-Baustein aller Plattformen (B-898 R10 E8): Beschriftung, Stil und Anordnung stehen je
// einmal hier, die Plattformweiche (`#if os(tvOS)`) nur in dieser Datei. Die Zustandsflächen schreiben jeden Knopf
// ohne eigene Weiche; `.focused` bleibt beim Aufrufer unter `#if os(tvOS)`.
//
//     DialogButtonStack(stacked: true, spacing: …) {
//         Button(action: …) { DialogButtonLabel(title: "Wiederholen") }
//             .dialogButtonStyle()
//     }

/// Rolle einer Aktionszeile und eines Dialogknopfs: neutral, oder zerstörerisch mit dem **Zeichen** in Statusrot
/// (`DestructiveActionLabel`) bei neutralem Text.
enum ActionRole {
    case neutral
    case destructive
}

/// Beschriftung eines Dialogknopfs. Sie füllt die gemeinsame Breite (Apple TV: die, die `DialogButtonLayout` vergibt;
/// iPhone und iPad: die Spaltenbreite). Zerstörerisch: gleiche Form und Größe, nur das **Zeichen** steht in Statusrot.
struct DialogButtonLabel: View {
    let title: LocalizedStringKey
    var symbol: String?
    var role: ActionRole = .neutral

    var body: some View {
        Group {
            if role == .destructive {
                DestructiveActionLabel(title, symbol: symbol ?? "trash")
            } else if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Knopfgruppe der Dialoge: Apple TV `TVDialogButtonRow` (gleich breit, mindestens 340 pt, nebeneinander solange sie
/// passen), iPhone und iPad eine Spalte in voller Breite. `stacked` hält die Knöpfe auf dem Apple TV untereinander
/// (senkrechter Fokusweg, N10).
struct DialogButtonStack<Content: View>: View {
    var stacked = false
    var spacing: CGFloat = Spacing.s24
    @ViewBuilder let content: Content

    var body: some View {
        #if os(tvOS)
        TVDialogButtonRow(stacked: stacked, spacing: spacing) { content }
        #else
        VStack(spacing: spacing) { content }
        #endif
    }
}

extension View {
    /// Stil der Dialogknöpfe: Apple TV `TVDialogButtonStyle` (`onCard`: Karte statt Boden), iPhone und iPad
    /// `.leinwandSecondary` mit Rand, wo die Fläche nicht trägt.
    @ViewBuilder
    func dialogButtonStyle(onCard: Bool = false) -> some View {
        #if os(tvOS)
        tvDialogButtonStyle(on: onCard ? .card : .floor)
        #else
        buttonStyle(.leinwandSecondary).modifier(DialogButtonOutline(onCard: onCard))
        #endif
    }
}

/// Dialogknopf auf iPhone und iPad (E8b, Plan 3.6): `.leinwandSecondary` plus der Rand `controlOutline`, **wo die Fläche
/// allein nicht trägt**. Die Fläche (`chipFill` = `elevatedBackground`) liegt hell nur 1,08:1 über dem Boden (unter
/// 1,1:1, und iOS hat keinen Fokusring) und auf einer Karte gleicher Fläche bei 1,00:1; dunkel auf dem Boden reichen
/// 1,23:1 mit der Beschriftung als Träger. Die Entscheidung ist `DialogButtonLayout.showsOutline` (ohne Fokus).
/// `SecondaryActionButtonStyle` im Paket bleibt unverändert.
struct DialogButtonOutline: ViewModifier {
    /// Der Knopf steht in einer Karte mit der Fläche `elevatedBackground` (Statuskarte, Formularzeile).
    var onCard: Bool

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay {
            if DialogButtonLayout.showsOutline(isLight: colorScheme == .light, onCard: onCard, isFocused: false) {
                Capsule()
                    .strokeBorder(DesignTokens.controlOutline(for: colorScheme), lineWidth: Spacing.hairline)
                    .allowsHitTesting(false)
            }
        }
    }
}
