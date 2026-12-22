import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Ergebnis EINES Add-Source-Versuchs — der Wert-Typ hinter `TVAddSourceFormScreen`s lokaler
/// `.navigationDestination(item:)` (B-525 Task 5, eigener Wert-Typ statt einer zweiten
/// `TVSettingsRoute`-Registrierung). `Identifiable` über eine reine String-`id`: ändert sich die
/// ID (z. B. neue Fehlermeldung nach „Erneut versuchen"), tauscht SwiftUI die gepushte Destination
/// aus — bleibt sie gleich, aktualisiert sich der bereits gepushte Screen nur in-place.
enum AddSourceOutcome: Identifiable, Hashable {
    /// 5c: `sourceID` fürs „Als aktive Quelle verwenden", `displayName` für den Titeltext,
    /// `summary` für die geladenen Zähler (`ImportSummary`, wiederverwendet — keine eigene
    /// Zähl-Logik).
    case success(sourceID: UUID, displayName: String, summary: ImportSummary)
    /// 5d: bereits sanitierter Klartext (`SourceFormLogic.errorDescription`/`ImportError.userMessage`
    /// — nie ein rohes `error.localizedDescription`, ADR 0002).
    case failure(message: String)

    var id: String {
        switch self {
        case .success(let sourceID, _, _): "success-\(sourceID.uuidString)"
        case .failure(let message): "failure-\(message)"
        }
    }

    // `navigationDestination(item:)` verlangt `Hashable` — `ImportSummary` (Teil von `.success`)
    // ist bewusst nur `Equatable` (Package-Typ, keine Hashable-Notwendigkeit dort), automatische
    // Synthese scheitert deshalb. `id` legt die Identität hier bereits eindeutig fest (sourceID
    // bzw. Fehlertext), Gleichheit/Hash leiten sich deshalb rein daraus ab.
    static func == (lhs: AddSourceOutcome, rhs: AddSourceOutcome) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Erfolg/Fehler 5c/5d (Handoff „Quelle hinzufügen"): wird von `TVAddSourceFormScreen` GEPUSHT
/// (`.navigationDestination(item:)`), sobald das globale Import-Overlay sich nach einem
/// abgeschlossenen Lauf wieder schließt — s. dortige Doku zur Overlay-Beobachtung. Das Formular
/// bleibt darunter unverändert im `NavigationStack` stehen (Muster `CredentialPairingReceiveView`):
/// „Eingaben ändern" poppt hier nur diesen Screen weg, die Feldwerte sind unangetastet.
struct TVAddSourceResultScreen: View {
    let outcome: AddSourceOutcome
    /// „Als aktive Quelle verwenden" (nur 5c) — setzt `activeSourceIDRaw` in
    /// `TVAddSourceFormScreen` (dort das `@AppStorage`, damit `TVSettingsSourcesPane` denselben
    /// `UserDefaults`-Schlüssel nutzt).
    let onActivate: (UUID) -> Void
    /// „Fertig" (5c) — poppt den KOMPLETTEN Flow zurück ins Quellen-Pane (`onFinish`-Kette aus
    /// `TVAddSourceTypeScreen`).
    let onDone: () -> Void
    /// „Erneut versuchen" (nur 5d) — `TVAddSourceFormScreen` entscheidet selbst, ob das ein voller
    /// Neuversuch (Anlegen schlug schon fehl) oder nur ein Retry des Imports ist (Quelle existiert
    /// bereits, s. dortige `retryFromResultScreen`-Doku).
    let onRetry: () -> Void

    /// Durchmesser des Kreises über dem Titel.
    private static let circleDiameter: CGFloat = 140 // raster-ausnahme: Kreis des Ergebnisses, größer als jedes Symbolfeld
    /// Breite der Spalte des Ergebnisses.
    private static let columnWidth: CGFloat = 800 // raster-ausnahme: Spaltenbreite des Ergebnisses laut Handoff

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isPrimaryFocused: Bool

    var body: some View {
        Group {
            switch outcome {
            case .success(let sourceID, let displayName, let summary):
                successContent(sourceID: sourceID, displayName: displayName, summary: summary)
            case .failure(let message):
                failureContent(message: message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        .defaultFocus($isPrimaryFocused, true)
    }

    // MARK: - 5c Erfolg

    private func successContent(sourceID: UUID, displayName: String, summary: ImportSummary) -> some View {
        VStack(spacing: Spacing.s32) {
            successCircle
            Text("\(String(displayName)) hinzugefügt")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            // Wiederverwendet `ImportSummary.countsSummary`/`partialFailureSummary`
            // (`ImportProgressScreen.swift`, dort bewusst nicht `private` — B-525 Task 5 dupliziert
            // keine eigene Zähl-Formatierung).
            VStack(spacing: Spacing.s8) {
                Text(summary.countsSummary)
                if let partialFailureSummary = summary.partialFailureSummary {
                    Text(partialFailureSummary)
                }
            }
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .multilineTextAlignment(.center)

            DialogButtonStack {
                dialogButton("Als aktive Quelle verwenden") {
                    onActivate(sourceID)
                    onDone()
                }
                .focused($isPrimaryFocused)

                dialogButton("Fertig", action: onDone)
            }
        }
        .padding(Spacing.s48)
        .frame(maxWidth: Self.columnWidth)
    }

    private var successCircle: some View {
        ZStack {
            Circle()
                .fill(DesignTokens.elevatedBackground(for: colorScheme))
                .frame(width: Self.circleDiameter, height: Self.circleDiameter)
            Image(systemName: "checkmark")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        }
        .accessibilityHidden(true)
    }

    // MARK: - 5d Fehler

    private func failureContent(message: String) -> some View {
        VStack(spacing: Spacing.s32) {
            failureCircle
            Text("Quelle konnte nicht hinzugefügt werden")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            Text(message)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .accessibilityLabel(Text("Fehler: \(String(message))"))

            DialogButtonStack {
                dialogButton("Erneut versuchen", action: onRetry)
                    .focused($isPrimaryFocused)

                // Poppt NUR diesen Screen — das Formular darunter behält seine Feldwerte
                // unverändert (Handoff: „Eingaben bleiben erhalten").
                dialogButton("Eingaben ändern") { dismiss() }
            }
        }
        .padding(Spacing.s48)
        .frame(maxWidth: Self.columnWidth)
    }

    private var failureCircle: some View {
        ZStack {
            Circle()
                .fill(DesignTokens.elevatedBackground(for: colorScheme))
                .frame(width: Self.circleDiameter, height: Self.circleDiameter)
            Image(systemName: "xmark")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
        }
        .accessibilityHidden(true)
    }

    // MARK: - Buttons

    /// Dialogknopf (neutral, Breite über `TVDialogButtonRow`; Reihenfolge und Vorfokus wie bisher, N10).
    private func dialogButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DialogButtonLabel(title: title)
        }
        .dialogButtonStyle()
    }
}
