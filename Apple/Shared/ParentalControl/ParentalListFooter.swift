import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Was am **Ende einer Kategorieliste** steht (B-876 PR 7, Nutzerentscheid 1): Gesperrtes bleibt
/// verborgen, nur eine neutrale Zeile führt zur PIN. Nach der PIN zeigt die Liste alles mit
/// Schloss, und dieselbe Stelle bietet „Wieder sperren".
///
/// **Neutral:** Die Zeile nennt weder Namen noch Zahlen des Verborgenen — sie erscheint nur, wenn
/// es in genau dieser Liste etwas Gesperrtes gibt (`hasLockedContent` kommt vom Lesepfad).
enum ParentalListFooter: Equatable {
    /// „Gesperrte Inhalte anzeigen": öffnet die PIN-Eingabe.
    case showLocked
    /// „Wieder sperren": sperrt die offene Sitzung sofort.
    case relock

    /// Stabile Kennung der Zeile bzw. Karte — gleich in beiden Zuständen, damit der tvOS-Fokus nach
    /// der PIN auf derselben Karte bleibt.
    static let stableID = "parental-list-footer"

    /// - `hasLockedContent`: der Lesepfad hat in dieser Liste etwas verborgen.
    /// - `hasMarkedLocked`: die Liste zeigt (bei offener Sitzung) gesperrte Einträge mit Schloss.
    @MainActor
    static func resolve(
        hasLockedContent: Bool, hasMarkedLocked: Bool, model: ParentalControlModel
    ) -> ParentalListFooter? {
        guard model.isOffered, model.isLoaded, model.hasPIN else { return nil }
        if model.isSessionOpen { return hasMarkedLocked ? .relock : nil }
        return hasLockedContent ? .showLocked : nil
    }

    var title: LocalizedStringKey {
        switch self {
        case .showLocked: "Gesperrte Inhalte anzeigen"
        case .relock: "Wieder sperren"
        }
    }

    var systemImage: String {
        switch self {
        case .showLocked: "lock.fill"
        case .relock: "lock.open.fill"
        }
    }

    var accessibilityHint: LocalizedStringKey {
        switch self {
        case .showLocked: "Fragt nach der PIN"
        case .relock: "Verbirgt gesperrte Inhalte wieder"
        }
    }

    /// Führt die Aktion aus: „Wieder sperren" sofort, „anzeigen" über die PIN-Eingabe (`present`).
    @MainActor
    func perform(model: ParentalControlModel, present: (ParentalPINMode) -> Void) {
        switch self {
        case .showLocked: present(.unlock)
        case .relock: model.relock()
        }
    }
}

extension View {
    /// Die PIN-Eingabe aus einer Liste heraus: iPhone/iPad als Blatt, Apple TV als Vollbild.
    @ViewBuilder
    func parentalUnlockPresentation(item: Binding<ParentalPINMode?>) -> some View {
        #if os(tvOS)
        fullScreenCover(item: item) { mode in
            TVParentalPINScreen(mode: mode) { _ in }
        }
        #else
        sheet(item: item) { mode in
            ParentalPINSheet(mode: mode) { _ in }
        }
        #endif
    }
}

#if !os(tvOS)
/// Die Zeile am Listenende auf iPhone und iPad. In `CatalogCategoryList` wie eine Kategoriezeile
/// gesetzt (`leinwandCategoryRow`), aber bewusst ohne Zähler und Pfeil: Sie ist eine Aktion, kein Ziel.
struct ParentalListFooterRow: View {
    let footer: ParentalListFooter
    let horizontalInset: CGFloat

    @Environment(ParentalControlModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var sheetMode: ParentalPINMode?

    var body: some View {
        Button {
            footer.perform(model: model) { sheetMode = $0 }
        } label: {
            Label(footer.title, systemImage: footer.systemImage)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.vertical, Spacing.s12)
                .frame(maxWidth: .infinity, minHeight: ControlMetrics.listRowMinHeight, alignment: .leading)
                // Nur Debug: Messmarke für den Messtest der Kategorienliste (Randlinie).
                .designMeasured("parental-footer")
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .leinwandCategoryRow(horizontalInset: horizontalInset, colorScheme: colorScheme)
        .accessibilityHint(footer.accessibilityHint)
        .parentalUnlockPresentation(item: $sheetMode)
    }
}
#endif

#if os(tvOS)
/// Apple TV: PIN-Eingabe der letzten Karte am Bildschirm und Fokus zurück auf diese Karte.
///
/// - Die Vollbild-Ebene hängt am Bildschirm, **nicht** an der Karte: Eine Ebene an einer Karte im
///   Raster gab den Fokus an die Standard-Fokus-Regel des Rasters zurück, und die Fernbedienung
///   erreichte das Ziffernfeld nicht (am Simulator gemessen).
/// - Die Liste lädt nach der PIN (und nach „Wieder sperren") neu und baut sich dabei um; die
///   Standard-Fokus-Regel würde auf die erste Kategorie springen. Deshalb setzt der Neuaufbau den
///   Fokus erst nach dem Aufbau erneut auf die Karte (die in beiden Zuständen dieselbe Kennung trägt).
/// - **Ursache des früheren Fokussprungs (B-876 PR 9, am Simulator gemessen):** Der Neuaufbau setzt die
///   Liste nach oben zurück, und das Raster ist lazy — die Karte am Listenende existiert dann noch gar
///   nicht, ein `@FocusState`-Wert auf sie findet kein Ziel, und die Standard-Fokus-Regel nimmt die erste
///   Karte. Darum scrollt `scrollToEnd` zuerst ans Ende, erst danach wird der Fokus gesetzt.
struct TVParentalFooterSupport<Groups: Equatable>: ViewModifier {
    @Binding var sheetMode: ParentalPINMode?
    @Binding var restoresFocus: Bool
    let groups: Groups
    let isSessionOpen: Bool
    let focusedCardID: FocusState<String?>.Binding
    /// Scrollt die Liste ans Ende, damit die lazy gebaute letzte Karte existiert, bevor sie den Fokus bekommt.
    let scrollToEnd: () -> Void

    func body(content: Content) -> some View {
        content
            .parentalUnlockPresentation(item: $sheetMode)
            .onChange(of: sheetMode) { old, new in
                guard old != nil, new == nil else { return }
                if isSessionOpen { restoreFocus() } else { restoresFocus = false }
            }
            .onChange(of: groups) {
                guard restoresFocus else { return }
                restoresFocus = false
                restoreFocus()
            }
    }

    private func restoreFocus() {
        let binding = focusedCardID
        let scroll = scrollToEnd
        Task { @MainActor in
            for delay in [250, 600] {
                try? await Task.sleep(for: .milliseconds(delay))
                scroll()
                try? await Task.sleep(for: .milliseconds(250))
                binding.wrappedValue = ParentalListFooter.stableID
            }
        }
    }
}

/// Zustand der Karte am Listenende nach der PIN: „Fokus zurücksetzen" ist offen, und die Scrollposition der
/// Liste, damit vor dem Fokus ans Ende gescrollt werden kann (LiveTV bündelt beides in einem Wert).
struct TVFooterRestoreState {
    var restoresFocus = false
    var scroll = ScrollPosition(edge: .top)
}
#endif
