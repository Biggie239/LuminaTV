import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// B-877: Wie die Startseite auf ausgeblendete Inhaltsbereiche reagiert. Favoriten lesen Reihenbau,
// Plakat-Laden und „alle anzeigen" über `filteredByVisibleKinds` — EIN Filter, damit sie aus
// demselben Schnappschuss speisen (Lehre aus B-786). Weiterschauen filtert schon beim Sammeln,
// vor seinem 40er-Deckel (`continueWatchingEntries`).

extension HomeContent.HomeFavoriteEntry {
    var kind: ChannelKind {
        switch self {
        case .channel(let channel): channel.kind
        case .series: .series
        }
    }
}

extension HomeContent {
    func filteredByVisibleKinds(_ entries: [HomeFavoriteEntry]) -> [HomeFavoriteEntry] {
        ContentSectionVisibility.filterByKind(
            entries, visible: ContentSectionVisibility.visible(), kind: \.kind
        )
    }
}

extension HomeSectionLabel {
    /// Ob ein Bereich der Startseite nur fehlt, weil seine Art ausgeblendet ist (Filme aus nimmt
    /// Bühne, Beliebte Filme und Filme entdecken mit). Das Blatt „Startseite anpassen" blendet
    /// solche Zeilen ab und sagt, wo man sie wieder einblendet.
    static func isHiddenByContentSection(_ section: HomeSection) -> Bool {
        // B-979 PR 2: Bei gewählten Favoriten bleibt die Bühne mit Serien sichtbar, auch wenn Filme aus sind.
        let favoritesChosen = ActiveSourceStore.storedID().map {
            HeroGroupSelectionStore.favoritesChosen(sourceID: $0)
        } ?? false
        return ContentSectionVisibility.isHiddenByContentSection(
            section, visible: ContentSectionVisibility.visible(), favoritesStageChosen: favoritesChosen
        )
    }

    /// Der Hinweis unter einer abgeblendeten Zeile.
    static var hiddenByContentSectionHint: LocalizedStringKey {
        "Einblenden unter Einstellungen › Mediathek › Bereiche"
    }
}

/// B-918: Warum zeigt die Startseite den Marken-Leerzustand „keine Quelle"?
///
/// **Anlass:** Am iPhone blitzte er beim Tab-Wechsel auf (App kurz vorher geöffnet, Jugendschutz
/// aktiv, aus Mehr → Downloads zurück auf Start), obwohl eine Quelle eingerichtet war. Im
/// Simulator ließ sich das nicht nachstellen. Der Zustand erscheint, wenn die gefilterte
/// `sources`-Abfrage leer ist — entweder ist keine aktive Quelle aufgelöst (Sentinel), oder die
/// Abfrage liefert für eine aufgelöste Quelle nichts. Die Zeile trennt genau diese Zweige.
///
/// **Felder** — nur Wahrheitswerte, Zahlen und der Zustand des Quellwechsels, keine Kennung,
/// kein Name, keine Adresse:
/// - `resolved`: Wurde der Ansicht eine aktive Quelle übergeben?
/// - `stored`: Steht in `activeSourceID` (UserDefaults) eine lesbare Kennung?
/// - `storedMatches`: Ist sie dieselbe wie die übergebene?
/// - `total`: Wie viele Quellen hat der Speicher insgesamt (`-1`: Zählen schlug fehl)?
/// - `storedExists`: Gibt es die gespeicherte Quelle im Speicher? `yes`, `no`, `-` (keine
///   gespeicherte Kennung) oder `error` (Zählen schlug fehl — kein Beleg für eine veraltete Wahl).
/// - `switchPhase`: Phase des Quellwechsels (`idle` im Normalfall).
///
/// **Die Zeile belegt das Erscheinen des SwiftUI-Zweigs, nicht ein sichtbares Aufblitzen:** Die
/// Startseite kann unter dem Vollbild eines Quellwechsels aufgebaut werden. Erst zusammen mit
/// `switchPhase` (nicht `idle`: verdeckt) ist ein Treffer als Aufblitzen zu lesen.
extension HomeContent {

    func logBrandedEmptyStateShown() {
        let storedID = ActiveSourceStore.storedID()
        let total = (try? modelContext.fetchCount(FetchDescriptor<Source>())) ?? -1
        let storedExists: String
        if let storedID {
            let descriptor = FetchDescriptor<Source>(predicate: #Predicate { $0.id == storedID })
            if let count = try? modelContext.fetchCount(descriptor) {
                storedExists = count > 0 ? "yes" : "no"
            } else {
                storedExists = "error"
            }
        } else {
            storedExists = "-"
        }
        let phase = String(describing: sourceSwitchCoordinator.state.phase)
        Log.homeEmptyState.notice(
            """
            home-empty resolved=\(activeSourceID != nil, privacy: .public) \
            stored=\(storedID != nil, privacy: .public) \
            storedMatches=\(storedID != nil && storedID == activeSourceID, privacy: .public) \
            total=\(total, privacy: .public) \
            storedExists=\(storedExists, privacy: .public) \
            switchPhase=\(phase, privacy: .public)
            """
        )
    }

    /// B-918: Warum zeigt die Startseite den Hinweis „Katalog leer" unter der Kopfleiste?
    ///
    /// Gegenstück zu `home-empty` für den zweiten Leerzustand (Fix in #722). Wie dort belegt die
    /// Zeile das Erscheinen des Zweigs; ob er sichtbar aufblitzte, sagt erst die Folge der Zeilen.
    /// Felder, nur Wahrheitswerte, Zahlen und Aufzählungsnamen:
    /// - `lock`: Jugendschutz-Stand (`off`, `unlocked`, `enforced`, `lockEverything`) und
    ///   `catalog`: die Katalog-Nummer der Lese-Epoche.
    /// - `railsEpochCurrent`: Wurden die Reihen unter der jetzigen Epoche gebaut?
    /// - `reflectsDiscover`: Kannte ihr Aufbau ein gültiges Entdecken-Ergebnis?
    /// - `rails`/`hero`: Anzahl der gezeigten Reihen und Bühnen-Titel.
    /// - `discover`: Anzahl der Entdecken-Sektionen, `discoverRuns`: abgeschlossene Läufe,
    ///   `discoverPermitted`: gelten sie unter der jetzigen Epoche?
    /// - `live`: Hat die Quelle Live-Inhalte?
    func logCatalogEmptyStateShown() {
        let epoch = currentLockEpoch
        let lock = switch epoch.scope.snapshot {
        case .off: "off"
        case .unlocked: "unlocked"
        case .enforced: "enforced"
        case .lockEverything: "lockEverything"
        }
        let shown = shownRailData
        Log.homeEmptyState.notice(
            """
            home-catalog-empty lock=\(lock, privacy: .public) \
            catalog=\(epoch.catalog, privacy: .public) \
            railsEpochCurrent=\(railData.epoch == epoch, privacy: .public) \
            reflectsDiscover=\(shown.reflectsCompletedDiscover, privacy: .public) \
            rails=\(shown.allRails.count, privacy: .public) \
            hero=\(shown.heroSlides.count, privacy: .public) \
            discover=\(discoverSections.count, privacy: .public) \
            discoverRuns=\(discoverLoad.completedRuns, privacy: .public) \
            discoverPermitted=\(isDiscoverDataPermitted, privacy: .public) \
            live=\(hasLiveContent, privacy: .public)
            """
        )
    }
}
