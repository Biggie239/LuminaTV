import SwiftUI
import IPTVDesignSystem
import IPTVSync
#if os(tvOS)
import IPTVTopShelf
#endif

@Observable
@MainActor
final class AppRouter {
    /// **Der Tab ist immer sichtbar** (B-877): Ein Inhalts-Tab, der ausgeblendet ist, wird beim
    /// Setzen auf den ersten sichtbaren Bereich geklemmt. Suche, Mehr und Einstellungen sind nie
    /// ausblendbar und bleiben unberührt.
    var selectedTab: AppTab {
        didSet {
            // B-908 P4e-1: Jeder Wechsel zählt hoch. Ein Tipp, der in einem Tab entstand und beim Rücklauf einen
            // anderen (oder nach Hin- und Rückwahl denselben) vorfindet, gilt nicht mehr.
            if selectedTab != oldValue { tabGeneration += 1 }
            clampSelectedTab()
        }
    }
    /// Nur steigend: Zahl der Tab-Wechsel seit dem Start.
    private(set) var tabGeneration = 0
    private let defaults: UserDefaults

    /// Öffnet im ersten sichtbaren Bereich — ohne Start nicht auf der Startseite, die es dann
    /// nicht gibt (B-877). `didSet` greift im `init` nicht, deshalb wird hier direkt aufgelöst.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selectedTab = AppTab(ContentSectionVisibility.landingSection(
            visible: ContentSectionVisibility.visible(defaults: defaults)
        ))
    }

    /// Klemmt die Auswahl auf einen sichtbaren Bereich. Wird auch aufgerufen, wenn sich die
    /// Sichtbarkeit ändert (`AppRootView` beobachtet den Zähler).
    func clampSelectedTab() {
        guard let section = selectedTab.contentSection else { return }
        let resolved = ContentSectionVisibility.resolve(
            requested: section, visible: ContentSectionVisibility.visible(defaults: defaults)
        )
        if resolved != section { selectedTab = AppTab(resolved) }
    }
    var shouldOpenSettingsFromMore = false
    /// B-953: **Route der Einstellungen im Mehr-Tab an einer Stelle** (iOS/iPadOS). Die Navigations-Bindings in
    /// `MoreHubView` und `SettingsView` lesen und schreiben diese Werte direkt, auch bei System-Pops (Zurück-Wischen);
    /// es gibt keine nachträglich gepflegte Kopie. `AppRootView` leitet daraus beim Sperren ab, ob der Mehr-Tab abgeräumt
    /// wird: Verdeckte Ebenen eines `NavigationStack` werden nicht aktualisiert, eine Abräum-Regel dort griff nie.
    var moreShowsSettings = false {
        didSet {
            #if os(iOS)
            // Mit den Einstellungen schließt auch ihre Seite; sonst schlüge das nächste Öffnen sie von selbst wieder auf.
            if !moreShowsSettings { settingsSelectedPage = nil }
            #endif
        }
    }
    #if os(iOS)
    /// Die in den Einstellungen offene Seite (`navigationDestination(item:)` in `SettingsView`).
    var settingsSelectedPage: SettingsPage?
    #endif

    /// Sensibler Bereich der offenen Einstellungsseite im Mehr-Tab, sonst `nil` (tvOS: immer `nil`, dort räumt
    /// `TVSettingsSplitView` selbst ab).
    var settingsOpenGatedArea: ParentalSensitiveArea? {
        #if os(iOS)
        moreShowsSettings ? settingsSelectedPage?.gatedArea : nil
        #else
        nil
        #endif
    }
    /// Zielzustand „öffne die Einstellungen dieser Quelle" (B-733 PR 5, Blocker 1). Bewusst HIER
    /// statt am `ImportFlowController`: Der Router lebt unabhängig davon, ob die Ziel-Ansicht
    /// gerade instanziiert ist — anders als das vorherige Feld am Controller, das nur eine
    /// `.onChange`-Verdrahtung in einer VIELLEICHT lebenden Ansicht auslöste und die Tab-Auswahl
    /// gar nicht anfasste.
    ///
    /// **Leser aktuell nur `SettingsView`/`SettingsSourcesPage` (iOS)**, per `.task(id:)` statt `.onChange`, damit auch
    /// der Fall greift, in dem die Ansicht wegen dieses Tab-Wechsels ERST JETZT entsteht
    /// (Regelfall, nicht Randfall — s. Nachtrag T2). `TVSettingsSplitView` liest dieses
    /// Feld bewusst NICHT (Nutzerentscheid 2026-08-22, PR 5): Der zugehörige tvOS-Knopf entfällt
    /// in diesem PR, weil `TVSourceDetailScreen` noch kein XMLTV-Feld hat — das echte
    /// Bearbeiten-Formular samt tvOS-Konsument folgt als eigener PR 6.
    var pendingSourceEditID: UUID?
    /// B-737: „Quelle hinzufügen" aus dem leeren Startzustand (`HomeContent.emptyState`) — führt
    /// direkt in den Anlege-Flow statt nur in die Einstellungen. Anders als `pendingSourceEditID`
    /// trägt diese Anfrage die Einmaligkeit im Typ selbst (Consume-Methode mit Bool-Rückgabe statt
    /// eines rohen Bools, den jeder Konsument selbst löschen müsste) — begründete Abweichung vom
    /// Bestand (Plan B-737 §3), weil ihr Verfall unter einem offenen Import-Vollbild Vertragsteil
    /// ist, nicht optionales Detail. `private(set)`, weil nur `resolveAddSourceRequest`/
    /// `consumeAddSourceRequest(isImportPresented:)` unten den Zustand ändern dürfen.
    private(set) var isAddSourceRequested = false

    func openSettings() {
        #if os(tvOS)
        selectedTab = AppTab.settingsEntryTab(usesMoreHub: false)
        #else
        // B-953: Sind die Einstellungen schon offen, genügt die Tab-Wahl. Ein Merker bliebe sonst stehen,
        // solange der Mehr-Hub verdeckt ist, und schlüge die Einstellungen nach dem Abräumen beim Sperren wieder auf.
        if !moreShowsSettings { shouldOpenSettingsFromMore = true }
        selectedTab = AppTab.settingsEntryTab(usesMoreHub: true)
        #endif
    }

    /// B-953: Schließt die Route der Einstellungen im Mehr-Tab, bevor `AppRootView` den Stapel beim Sperren neu aufbaut —
    /// samt eines noch nicht verbrauchten Öffnungsmerkers dieses Stapels. Aufträge (`isAddSourceRequested`,
    /// `pendingSourceEditID`) bleiben liegen und warten beim nächsten Öffnen hinter dem Tor; eine **neue** Anfrage nach dem
    /// Abräumen öffnet die Einstellungen wieder.
    func closeSettingsRouteForLock() {
        shouldOpenSettingsFromMore = false
        moreShowsSettings = false
    }

    /// Öffnet die Einstellungen UND merkt sich, welche Quelle dort aufgeschlagen werden soll
    /// (B-733 PR 5, Blocker 1). Auf beiden Plattformen ein Weg: `openSettings()` wechselt den Tab,
    /// `pendingSourceEditID` trägt das Ziel unabhängig vom Lebenszyklus der Zielansicht dorthin.
    func openSourceSettings(sourceID: UUID) {
        // §3.7: Vorrang für die Quellenbearbeitung — eine liegen gebliebene Add-Anfrage verfällt
        // hier, statt später gleichzeitig mit `pendingSourceEditID` zum Konsum anzustehen.
        isAddSourceRequested = false
        pendingSourceEditID = sourceID
        openSettings()
    }

    /// Öffnet die Einstellungen und merkt sich, dass danach direkt der Anlege-Flow starten soll
    /// (B-737, Plan §3). §3.7: Bei Gleichstand gewinnt eine bereits laufende Quellenbearbeitung —
    /// die Add-Anfrage wird dann gar nicht erst gesetzt, statt den Vorrang der Auswertungsreihenfolge
    /// der Konsumenten zu überlassen.
    func openAddSource() {
        guard pendingSourceEditID == nil else { return }
        isAddSourceRequested = true
        openSettings()
    }

    /// Ergebnis der reinen Konsum-Entscheidung (Plan §6, Vorbild `SettingsSourcesPage.resolvePendingSourceEdit`).
    enum AddSourceRequestOutcome: Equatable {
        /// Keine Anfrage gesetzt — der Konsument tut nichts.
        case none
        /// Anfrage gesetzt und kein Import-Vollbild sichtbar — der Konsument navigiert.
        case navigate
        /// Anfrage gesetzt, aber ein Import-Vollbild steht — sie verfällt, statt später doch noch
        /// zu feuern (§3.6, der Fehler aus B-733 PR 5).
        case discard
    }

    /// Reine Entscheidungsregel ohne Seiteneffekt, damit Import-Guard und Verfallsregel ohne
    /// Hosting eines Konsumenten (`SettingsView`, `TVSettingsSplitView`) testbar sind (Plan §6).
    static func resolveAddSourceRequest(isRequested: Bool, isImportPresented: Bool) -> AddSourceRequestOutcome {
        guard isRequested else { return .none }
        return isImportPresented ? .discard : .navigate
    }

    /// Konsumiert die Anfrage kontrolliert: löscht sie in jedem Fall außer `.none`, damit eine
    /// spätere Auswertung nicht erneut navigiert oder verwirft. Liefert `true` nur, wenn der
    /// Konsument tatsächlich navigieren soll.
    @discardableResult
    func consumeAddSourceRequest(isImportPresented: Bool) -> Bool {
        let outcome = Self.resolveAddSourceRequest(isRequested: isAddSourceRequested, isImportPresented: isImportPresented)
        switch outcome {
        case .none:
            return false
        case .navigate:
            isAddSourceRequested = false
            return true
        case .discard:
            isAddSourceRequested = false
            return false
        }
    }

    #if os(tvOS)
    /// B-747 PR 1: Geparster Deep Link von der Top-Shelf-Bühne, wartet auf den Konsum durch den
    /// Home-Stack. Muster `pendingSourceEditID`: Der Router trägt das Ziel unabhängig davon, ob
    /// die Zielansicht gerade lebt — `onOpenURL` feuert an der Wurzel, die Navigation entsteht
    /// erst, wenn der Home-Tab steht. `private(set)` + Consume-Methode (Muster
    /// `isAddSourceRequested`), damit kein zweiter Konsument dieselbe Anfrage noch einmal auswertet.
    private(set) var pendingTopShelfLink: TopShelfDeepLink?

    /// Nimmt den Link an und holt den Home-Tab nach vorn — die Detailseite gehört zum
    /// Inhaltskontext, nicht zu dem Tab, der zufällig offen war.
    ///
    /// **B-877:** Ist die Startseite oder die Art des Titels ausgeblendet, wird der Link
    /// verworfen — keine Navigation, kein Wechsel des Tabs.
    func openTopShelfLink(_ link: TopShelfDeepLink) {
        guard TopShelfLinkRouting.mayOpen(
            link, visible: ContentSectionVisibility.visible(defaults: defaults)
        ) else { return }
        pendingTopShelfLink = link
        selectedTab = .home
    }

    /// Konsumiert einmalig; jeder Aufruf löscht die Anfrage, damit ein erneuter Auswertungslauf
    /// (Tab-Wechsel, Neuaufbau des Stacks) nicht noch einmal navigiert.
    func consumeTopShelfLink() -> TopShelfDeepLink? {
        defer { pendingTopShelfLink = nil }
        return pendingTopShelfLink
    }
    #endif
}
