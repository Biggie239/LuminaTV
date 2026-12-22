import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Die quellengebundene Stack-Komposition der Inhalts-Tabs. Eigene Datei, damit
/// `AppRootView.swift` unter der SwiftLint-Zeilengrenze bleibt; Verhalten unverändert.
extension AppRootView {
    /// Ein Inhalts-Tab, dessen Stack an die aktive Quelle gebunden ist.
    ///
    /// Die Identität reißt beim Quellenwechsel jede gepushte Seite ab (B-730). Das ist nicht nur
    /// Kosmetik: Architektur-Regel 6 sagt, die aktive Quelle sei der einzige sichtbare
    /// Inhaltskontext — eine stehengebliebene Detailseite zeigt aber Inhalte der bisherigen.
    /// Auf Home kommt die innere `.id(HomePreparationID)` an `HomeContent` hinzu, weil SwiftData
    /// einen gesetzten `@Query`-Filter nicht aus einem geänderten init-Parameter neu ableitet.
    ///
    /// Der Zähler kommt direkt aus der Zustandsmaschine, nicht aus einer gespiegelten Zahl im
    /// Router: Sonst wechselte die innere `.id` schon in diesem Update-Pass und die äußere erst
    /// im nächsten — der teuerste Moment des Wechsels liefe zweimal an.
    ///
    /// Die Einstellungen bleiben bewusst außen vor: Dort wird der Wechsel ausgelöst, dorthin
    /// führt der Fehlerweg zurück, und sie zeigen keinen Katalog-Inhalt. Achtung, das sind je
    /// nach Plattform ZWEI verschiedene Orte — auf tvOS ein eigener Tab (`settingsStack`), auf
    /// iOS/iPadOS eine gepushte Seite im Mehr-Hub. Deshalb ist auch `moreStack` ausgenommen:
    /// Sonst risse `request()` genau die Seite ab, auf der der Nutzer eben getippt hat, und der
    /// Fehlerweg „Zur bisherigen Quelle" landete auf der Hub-Wurzel statt in der Quellenliste.
    func sourceScopedStack<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
        }
        .id(sourceSwitchCoordinator.homeRevealGeneration)
        .leinwandScreenBackground(colorScheme)
    }

    /// Die sichtbaren Inhaltsbereiche. Liest `contentSectionVisibilityRevision`, damit die View
    /// beim Umschalten neu rechnet.
    var visibleSections: [ContentSection] {
        _ = contentSectionVisibilityRevision
        return ContentSectionVisibility.visible()
    }

    /// Die vier Inhalts-Tabs (B-877): Ausgeblendete Bereiche haben keinen Tab. Der Router klemmt
    /// die Auswahl auf einen sichtbaren Bereich (`AppRouter.selectedTab`).
    @TabContentBuilder<AppTab>
    var contentTabs: some TabContent<AppTab> {
        if visibleSections.contains(.home) {
            Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: AppTab.home) { homeStack }
        }
        if visibleSections.contains(.films) {
            Tab(AppTab.films.title, systemImage: AppTab.films.systemImage, value: AppTab.films) { filmsStack }
        }
        if visibleSections.contains(.series) {
            Tab(AppTab.series.title, systemImage: AppTab.series.systemImage, value: AppTab.series) {
                seriesStack
            }
        }
        if visibleSections.contains(.liveTV) {
            Tab(AppTab.liveTV.title, systemImage: AppTab.liveTV.systemImage, value: AppTab.liveTV) {
                liveStack
            }
        }
    }

    var homeStack: some View {
        sourceScopedStack {
            HomeScreen(sceneID: sourceSwitchWindowID)
                #if os(tvOS)
                // B-747 PR 1: programmatisches Detail-Ziel für Top-Shelf-Links. INNERHALB des
                // Stacks (an dessen Wurzelinhalt), nur hier — der Link gehört zum Home-Kontext.
                .topShelfLinkNavigation()
                #endif
        }
    }

    var filmsStack: some View {
        sourceScopedStack { CatalogGridScreen(kind: .vod, title: "Filme") }
    }

    var seriesStack: some View {
        sourceScopedStack { CatalogGridScreen(kind: .series, title: "Serien") }
    }

    var liveStack: some View {
        sourceScopedStack { LiveListScreen() }
    }

    var searchStack: some View {
        sourceScopedStack { SearchScreen() }
    }

    /// Ohne Quellenbindung — siehe `sourceScopedStack`: Der Hub trägt auf iOS/iPadOS die
    /// Einstellungen und damit den Auslöser des Wechsels selbst.
    ///
    /// **Das gilt für den Hub, nicht für alles darin.** Suche und Downloads sind quellengebunden
    /// und schließen sich beim Wechsel selbst — siehe `MoreHubView`. Ohne das bliebe über den Weg
    /// Mehr → Suche → Detailseite eine Seite der bisherigen Quelle stehen, und die Zusage
    /// „jeder Inhalts-Tab" gälte nur auf tvOS, wo die Suche ein eigener Tab ist.
    var moreStack: some View {
        NavigationStack {
            MoreHubView()
        }
        // B-953: Neue Identität räumt den ganzen Stapel ab, wenn das Tor einer offenen Einstellungsseite sperrt
        // (`resetsMoreStackOnLock`).
        .id(moreStackGeneration)
        .leinwandScreenBackground(colorScheme)
    }

    /// B-953: Sperrt das Tor des Bereichs, dessen Seite in den Einstellungen des Mehr-Tabs offen ist, beginnt der Mehr-Tab
    /// neu bei seiner Startseite – wie der Wirt auf dem Apple TV (`TVSettingsSplitView`). Sonst lagen über „Quellen“ gepushte
    /// Unterseiten (Senderliste, Bearbeiten mit Zugangsdaten, Übertragung) nach der Rückkehr aus dem Hintergrund offen über
    /// der Sperrseite. Reine Regel für den Test.
    /// B-953: Die sensiblen Bereiche, deren Tor gerade offen ist.
    static func openSensitiveAreas(_ model: ParentalControlModel) -> Set<ParentalSensitiveArea> {
        Set(ParentalSensitiveArea.allCases.filter { model.gate(for: $0) == .open })
    }

    /// B-953: Räumt den Mehr-Tab ab, wenn das Tor der offenen Einstellungsseite gesperrt ist (`resetsMoreStackOnLock`).
    func resetMoreStackIfLocked(_ openAreas: Set<ParentalSensitiveArea>, router: AppRouter) {
        guard Self.resetsMoreStackOnLock(openSettingsArea: router.settingsOpenGatedArea, openAreas: openAreas) else { return }
        // Erst die Route schließen, dann den Stapel neu aufbauen: Der neue Mehr-Hub liest sie und schlüge sonst die
        // Einstellungen von selbst wieder auf.
        router.closeSettingsRouteForLock()
        moreStackGeneration += 1
    }

    static func resetsMoreStackOnLock(openSettingsArea: ParentalSensitiveArea?, openAreas: Set<ParentalSensitiveArea>) -> Bool {
        guard let openSettingsArea else { return false }
        return !openAreas.contains(openSettingsArea)
    }

    /// B-500: Einstellungen sind auf allen Plattformen ein eigener Tab. Vorher tvOS-only —
    /// iOS pushte den Hub aus dem Home-Stack (B-473), dessen Zahnrad-Einstieg auf dem iPad
    /// nicht reagierte. Ein Weg statt zwei.
    ///
    /// B-525: tvOS bekommt die neue Split-View-Shell (`TVSettingsSplitView`, Rail + Pane statt
    /// Formular-Endlosliste) — iOS/iPadOS bleiben unverändert bei `SettingsView()`, byte-identisch.
    ///
    /// B-525 Task 2: Auf tvOS bringt `TVSettingsSplitView` seinen EIGENEN `NavigationStack` (mit
    /// dem Drill-in-Pfad) mit — deshalb hier KEIN umschließender Stack für tvOS (sonst genesteter
    /// NavigationStack). iOS/iPadOS behalten den umschließenden `NavigationStack { SettingsView() }`
    /// unverändert.
    var settingsStack: some View {
        #if os(tvOS)
        TVSettingsSplitView()
            .leinwandScreenBackground(colorScheme)
        #else
        NavigationStack {
            SettingsView()
        }
        .leinwandScreenBackground(colorScheme)
        #endif
    }
}
