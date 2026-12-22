import SwiftData
import SwiftUI
import IPTVSync

/// B-720: Nach dem Wechsel in eine wirklich leere Quelle dieselbe Frage wie nach dem Sichern.
/// Seit dem Nutzerentscheid vom 2026-10-13 stellt sie auch eine zu alte Quelle (vormals stiller
/// Start, B-773/B-774) — der Dialog unterscheidet die beiden Anlässe nicht.
///
/// **Die Sichtbarkeit wird abgeleitet, nicht gespiegelt**. Ob der Dialog steht, ergibt
/// sich ausschließlich aus `coordinator.pendingRefreshOffer`. Eine eigene `@State`-Kopie
/// hätte genau die Fehlerklasse, die dieses Projekt schon einmal bezahlt hat: Der Koordinator nimmt
/// das Angebot an vier Stellen zurück — bei einem neuen Wechsel, beim Abschluss, beim Erscheinen
/// des Import-Vollbilds und beim Zurücksetzen. Keine davon erreichte eine lokale Kopie. Der Dialog
/// blieb dann sichtbar und bot eine Quelle an, die nicht mehr anstand.
///
/// **Das erledigt zugleich die zweite Hälfte:** `SourceSwitchCoordinator` ist prozessweit geteilt,
/// `ImportFlowController` entsteht dagegen je Szene. Auf einem iPad mit zwei Fenstern würden
/// deshalb beide fragen — **vorsorglich, nicht heute erreichbar:** Mehrfenster ist bewusst aus und
/// bleibt aus (`Design.md:21`), auf dem ausgelieferten Stand existiert nur eine Szene. Da die
/// Sichtbarkeit am geteilten Wert hängt, bliebe der Mechanismus auch mit einem zweiten Fenster
/// korrekt: Die Antwort im einen schlösse den Dialog im anderen mit.
///
/// **Der Import startet direkt aus der Aktion**, ohne Umweg über einen gemerkten Vorsatz. Ein
/// früherer Anlauf hat ihn hinter das Schließen gelegt, aus Sorge vor kollidierenden
/// Präsentationen — die es hier gar nicht gibt: `ImportProgressScreen` ist in `AppRootView` eine
/// gewöhnliche Ansicht im ZStack, kein Sheet und kein `fullScreenCover`. Damit entfallen der
/// Zwischenzustand und die Reihenfolgefrage ersatzlos.
struct EmptySourceRefreshDialogModifier: ViewModifier {
    let coordinator: SourceSwitchCoordinator
    let importController: ImportFlowController
    let container: ModelContainer

    /// **Der Dialog erbt die Sperre des Baums, aus dem er präsentiert wird.** `AppEntryView`
    /// schaltet alles unter Startbild, Onboarding und Reset-Vollbild per `.disabled` inert. Ein
    /// von dort präsentierter Dialog verlor „Jetzt" und war am Apple TV nicht fokussierbar
    /// (Gerätebefund 2026-10-13). Deshalb steht er nur, solange der Baum bedienbar ist.
    @Environment(\.isEnabled) private var isTreeEnabled

    func body(content: Content) -> some View {
        offer(on: content)
            // Der Koordinator erfährt die Sperre, damit unter ihr weder ein Angebot entsteht noch
            // ein Ticket verbraucht wird — und ein offenes Angebot zurückgenommen wird. Der
            // Start-/Vordergrund-Auslöser prüft neu, sobald der Baum wieder bedienbar ist
            // (`AutoRefreshTriggerID.isTreeEnabled`).
            .onChange(of: isTreeEnabled, initial: true) { _, isEnabled in
                coordinator.setRefreshOfferPresentable(isEnabled)
            }
    }

    /// **Auf iPhone und iPad ein Hinweisfenster, auf dem Apple TV der Auswahldialog.**
    ///
    /// Ein `confirmationDialog` wird auf dem iPad zum Popover, und dort blendet das System den
    /// Abbrechen-Knopf aus — geschlossen wird durch Tippen daneben. „Später" fehlte deshalb genau
    /// dort (Gerätebefund 2026-10-13, Build 19), während dieselbe App im Mac-Fenster und am
    /// Apple TV beide Knöpfe zeigte. Ein `alert` zeigt auf jeder Geräteklasse beide.
    /// tvOS bleibt beim Auswahldialog: Dort ist die Fokuslage auf „Jetzt" am Gerät abgenommen.
    @ViewBuilder
    private func offer(on content: Content) -> some View {
        #if os(tvOS)
        content.confirmationDialog(
            "Jetzt aktualisieren?", isPresented: isOffering, titleVisibility: .visible
        ) { offerActions }
        #else
        content.alert("Jetzt aktualisieren?", isPresented: isOffering) { offerActions }
        #endif
    }

    @ViewBuilder
    private var offerActions: some View {
        // **Die angebotene Quelle wird HIER festgehalten, nicht in der Aktion**: Das
        // Schließen des Dialogs setzt `pendingRefreshOffer` über die Bindung auf `nil`. Läse der
        // Knopf den Wert erst beim Tippen, hinge das Ergebnis daran, ob SwiftUI zuerst die Aktion
        // ausführt oder zuerst schließt — und im ungünstigen Fall startete gar kein Import, ohne
        // jede Meldung. Der Inhalts-Builder läuft beim Präsentieren; was er einfängt, ist
        // unabhängig davon gültig.
        let offered = coordinator.pendingRefreshOffer
        // „Jetzt" steht zuerst: Auf dem Apple TV liegt der Fokus damit ab Werk darauf.
        Button("Jetzt") {
            coordinator.dismissRefreshOffer()
            guard let offered else { return }
            importController.start(source: offered, container: container)
        }
        Button("Später", role: .cancel) {
            coordinator.dismissRefreshOffer()
        }
    }

    /// Der Dialog steht genau dann, wenn ein Angebot ansteht und der Baum bedienbar ist. Das
    /// Schließen — durch einen der Knöpfe oder durch eine Geste am Rand — nimmt das Angebot zurück.
    private var isOffering: Binding<Bool> {
        Binding(
            get: {
                RefreshOfferGate.mayPresent(
                    hasOffer: coordinator.pendingRefreshOffer != nil, isTreeEnabled: isTreeEnabled
                )
            },
            set: { isPresented in
                guard !isPresented else { return }
                coordinator.dismissRefreshOffer()
            }
        )
    }
}

extension View {
    func emptySourceRefreshDialog(
        coordinator: SourceSwitchCoordinator,
        importController: ImportFlowController,
        container: ModelContainer
    ) -> some View {
        modifier(EmptySourceRefreshDialogModifier(
            coordinator: coordinator,
            importController: importController,
            container: container
        ))
    }
}
