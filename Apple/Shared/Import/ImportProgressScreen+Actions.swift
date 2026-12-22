import SwiftUI
import IPTVDesignSystem

#if os(tvOS)
// Aktionsleiste des tvOS-Import-Overlays — ausgelagert aus `ImportProgressScreen`
// (SwiftLint `type_body_length`), keine Verhaltensänderung.
extension ImportProgressScreen {
    /// Immer mindestens EIN Button sichtbar, egal in welcher Phase — das Overlay ist nicht
    /// wegwischbar, ohne diese Garantie gäbe es während `.running` keinen Ausweg.
    ///
    /// B-567 (Apple-TV-Geräteabnahme 2026-07-23): Im Fehlerdialog waren die beiden Aktionen
    /// unterschiedlich breit/hoch, „Erneut versuchen" brach auf zwei Zeilen um und der Fokus war
    /// kaum erkennbar. E8 (N2/N7): Alle Aktionen sind neutral (`TVDialogButtonStyle`), gleich breit
    /// (`TVDialogButtonRow`, mindestens 340 pt), einzeilig und ohne Schrumpfen; die Hierarchie entsteht
    /// nur über Reihenfolge und Vorfokus (N10).
    var actionButtons: some View {
        DialogButtonStack {
            switch controller.phase {
            case .running:
                actionButton("Abbrechen", accessibilityLabel: "Import abbrechen") {
                    controller.cancel()
                }
            // Kein `let summary`: Auf tvOS wird die Zusammenfassung seit dem Entfallen des
            // "Quelleneinstellungen"-Knopfs nicht mehr gelesen. Die Bindung
            // blieb dabei stehen und erzeugte eine Compiler-Warnung — die einzige, die der
            // B-733-Stapel hinterlassen hat.
            case .finished:
                // `dismiss()` statt `cancel()`: hier läuft nichts mehr, das Overlay wird nur
                // geschlossen (siehe `ImportFlowController.dismiss()`).
                actionButton("Fertig", accessibilityLabel: "Schließen") {
                    controller.dismiss()
                }
                // Nutzerentscheid 2026-08-22 (PR 5, zu Blocker „tvOS-Knopf kollidiert mit dem
                // Add-Flow") — **weiterhin gültig nach PR 6** (B-733):
                // Der „Quelleneinstellungen"-
                // Knopf erscheint auf der Apple TV bewusst NICHT, obwohl `TVSourceEPGScreen`
                // (PR 6) das Eintragen einer eigenen XMLTV-Adresse jetzt ermöglicht. Der Knopf sitzt
                // im Import-Overlay, das über dem unsichtbaren Anlege-Ablauf schwebt und dessen
                // Schließen als „Import fertig" deutet — ein zweiter, gleichzeitig navigierender
                // Konsument würde genau den bereits behobenen Fehler wieder öffnen. Der Weg
                // zur Programmführer-Seite bleibt Einstellungen → Quelle → „Programmführer".
                // `shouldOfferSourceSettings` bleibt für den iOS-Weg (`PhoneImportProgressScreen`)
                // bestehen — dort unverändert genutzt.
            case .failed:
                // B-567 verlangt ausdrücklich: „Schließen" bleibt der SICHERE Standardfokus.
                // Deshalb bekommt es hier `.primary` (das Ziel, auf das `defaultFocus` und
                // `assertFocusUntilBound()` zeigen) — obwohl „Erneut versuchen" die optisch
                // prominente Aktion ist. Aussehen und Fokusziel sind bewusst entkoppelt, sonst
                // löste ein sofortiger Select-Druck einen erneuten Import statt des Schließens aus.
                actionButton("Schließen", accessibilityLabel: "Schließen", focusTarget: .primary) {
                    controller.dismiss()
                }
                actionButton(
                    "Erneut versuchen",
                    accessibilityLabel: "Import erneut versuchen",
                    focusTarget: .secondary
                ) {
                    controller.retry()
                }
            case .queueSummary:
                // W6: `retry()` wiederholt nur die ZULETZT gelaufene Einzelquelle — für eine
                // mehrteilige Bilanz mit potenziell mehreren, unterschiedlichen Fehlschlägen gibt
                // es keine sinnvolle „alles erneut versuchen"-Aktion. Nur „Schließen".
                actionButton("Schließen", accessibilityLabel: "Schließen") {
                    controller.dismiss()
                }
            }
        }
    }

    /// Einheitlicher Dialogknopf (E8): neutral, gleich breit über `TVDialogButtonRow`, einzeilig.
    ///
    /// `focusTarget` bestimmt NUR, welcher Button der Standardfokus ist. Aussehen und Fokus waren ursprünglich
    /// gekoppelt — dadurch lag der Startfokus im Fehlerdialog auf „Erneut versuchen", obwohl B-567 „Schließen" als
    /// sicheren Standard fordert. Standard ist `.primary`, weil jede Phase mit nur
    /// EINER Aktion genau diese fokussieren soll.
    func actionButton(
        _ title: LocalizedStringKey,
        accessibilityLabel: LocalizedStringKey,
        focusTarget: FocusTarget = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            DialogButtonLabel(title: title)
        }
        .dialogButtonStyle()
        .accessibilityLabel(Text(accessibilityLabel))
        // Bindet an `focusedButton`, damit `assertFocusUntilBound()` zurücklesen kann.
        .focused($focusedButton, equals: focusTarget)
    }
}
#endif
