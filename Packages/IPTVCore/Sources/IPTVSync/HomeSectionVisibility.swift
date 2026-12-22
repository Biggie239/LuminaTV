import Foundation
import IPTVModels

/// **Welche Bereiche die Startseite zeigt** (B-786 Teil 2, erweitert um Entdecken in B-797).
///
/// **Die Entdecken-Reihen standen hier zunächst bewusst nicht** — ihre Sichtbarkeit war allein die
/// Kategorienliste aus Teil 1, und ein zweiter Schalter daneben galt als zweite Wahrheit für
/// dieselbe Frage. **Nutzerentscheid 2026-09-06 (B-797): Sie bekommen ihren Schalter.** Die beiden
/// Wahrheiten widersprechen sich nicht, weil sie verschiedene Fragen beantworten und in einer
/// festen Rangfolge stehen:
///
/// - Der Schalter beantwortet **„will ich diese Reihe überhaupt?"** — gerätelokal und app-weit,
///   genau wie die fünf älteren Schalter.
/// - Die Kategorienliste beantwortet **„welche Kategorien, bei welcher Quelle?"** — je Quelle und
///   je Art.
///
/// **Der Schalter ist eine reine Anzeige-Sperre und fasst die Auswahl nie an** (Nutzerentscheid
/// 2026-09-06). AUS blendet die Reihe aus, egal was gewählt ist; AN stellt exakt die vorher
/// gewählten Kategorien wieder her. Ein Schalter, der die Auswahl leert, hätte den Nutzer bei
/// jedem Ausschalten seine Wahl gekostet — und hätte in acht getrennte Werte schreiben müssen
/// (vier Quellen mal zwei Arten), um einen app-weiten Zustand herzustellen.
///
/// **Was der Schalter NICHT kann:** Steht er auf AN und ist die Kategorienliste bewusst leer,
/// bleibt die Reihe trotzdem weg. Das ist keine Lücke, sondern die Rangfolge von oben — der
/// Schalter erlaubt die Reihe, er erzeugt keinen Inhalt. Der Fußtext der beiden Blätter sagt
/// deshalb weiterhin, wo die Kategorien liegen.
public enum HomeSection: String, CaseIterable, Sendable, Codable {
    case heroStage
    case continueWatching
    case favorites
    case trendingMovies
    case trendingSeries
    // Am Ende angehängt: `allCases` ist zugleich die Reihenfolge beider Blätter, und dort gehören
    // die Entdecken-Reihen unter die Trend-Reihen — dieselbe Folge wie auf der Startseite.
    case discoverMovies
    case discoverSeries
}

extension HomeSection {
    /// Der Schalter, der die Entdecken-Reihe dieser Art erlaubt — `nil` für jede Art ohne
    /// Entdecken-Reihe (B-797).
    ///
    /// **Die Zuordnung steht hier und nicht an der Aufrufstelle**, weil sie zweimal gebraucht
    /// wird: beim Laden der Sektionen und beim Bilden des Task-Schlüssels, der das Neuladen
    /// auslöst. Zwei Kopien liefen unweigerlich auseinander — und die Folge wäre still: Die
    /// Reihe verschwände erst beim nächsten fremden Anlass statt beim Umschalten.
    ///
    /// `.live` hat bewusst keine Entdecken-Reihe; die Live-Liste ist ein eigener Tab.
    public static func discover(for kind: ChannelKind) -> HomeSection? {
        switch kind {
        case .vod: .discoverMovies
        case .series: .discoverSeries
        case .live: nil
        }
    }
}

/// **Ob eine Entdecken-Art gezeigt und ob sie geladen wird** (B-797).
///
/// Die Entscheidung steht als eigener Typ, weil sie sonst nirgends prüfbar wäre: Beide
/// Aufrufstellen hängen an einer SwiftUI-View mit Umgebung, Datenbank-Kontext und `@Query` und
/// lassen sich nicht aufbauen. Dasselbe Muster wie `HomeRailPreheatPlan` und `CatalogHeroTaskID` —
/// die entscheidbare Hälfte wandert dorthin, wo ein Test sie erreicht.
///
/// **Zwei Zusagen hängen hier, und sie brauchen einander:**
///
/// 1. „Ausgeschaltet heißt sofort weg." Der Anzeige-Riegel wirkt beim Rendern, also im selben
///    Moment, in dem der Schalter umgelegt wird.
/// 2. „Ausgeschaltet heißt gar nicht erst laden." Eine übersprungene Art liest weder ihr
///    Gruppen-Verzeichnis noch Fenster und hinterlässt keine Plakat-Ziele.
///
/// Die zweite allein genügt nicht — sie wirkt erst, wenn der asynchrone Lauf zurückschreibt.
/// Die erste allein spart keine Arbeit.
public enum DiscoverLoadPlan {
    /// **Ob eine Entdecken-Reihe dieser Art überhaupt auf den Bildschirm darf.**
    ///
    /// Dieselbe Regel bedient **zwei** Aufgaben, und das ist
    /// Absicht:
    ///
    /// - Den **Anzeige-Riegel**: Eine bereits gebaute Sektion darf nach dem Ausschalten nicht
    ///   weiter gerendert und nicht weiter antippbar sein.
    /// - Den **Lade-Riegel** (`kindsToLoad`): Was nicht gezeigt wird, wird gar nicht erst geholt.
    ///
    /// **Warum zwei Riegel und nicht einer:** Der Ladelauf ist asynchron. Zwischen dem Umlegen
    /// des Schalters und dem Zurückschreiben des neuen Standes vergeht Zeit — mindestens eine
    /// Verzeichnis-Abfrage, bei einem großen Katalog spürbar. In diesem Fenster hielte die
    /// Oberfläche sonst weiter den alten Schnappschuss und zeigte die gerade abgeschaltete Reihe
    /// samt tappbaren Karten. Ein Lade-Riegel allein macht die Zusage also erst verzögert wahr.
    /// Eine frühere Fassung dieses PRs behauptete das Gegenteil; das war falsch.
    public static func shows(
        kind: ChannelKind,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let section = HomeSection.discover(for: kind) else { return true }
        // B-877: Eine ausgeblendete Art lädt und zeigt auch keine Entdecken-Reihe.
        guard ContentSectionVisibility.isVisible(.section(for: kind), defaults: defaults) else {
            return false
        }
        return HomeSectionVisibility.isVisible(section, defaults: defaults)
    }

    /// Die Arten in Ladereihenfolge, deren Entdecken-Reihe eingeschaltet ist.
    ///
    /// Die Reihenfolge stammt aus `candidates` und nicht aus einer Sortierung: Sie ist die
    /// Anzeigefolge der Startseite (Filme vor Serien) und darf sich durch das Filtern nicht
    /// drehen.
    public static func kindsToLoad(
        candidates: [ChannelKind] = [.vod, .series],
        defaults: UserDefaults = .standard
    ) -> [ChannelKind] {
        candidates.filter { shows(kind: $0, defaults: defaults) }
    }
}

/// Geräte-lokale Sichtbarkeit der Startseiten-Bereiche.
///
/// **Gespeichert werden nur die AUSGESCHALTETEN Bereiche** — als Abweichung von der
/// Werkseinstellung, dasselbe Muster wie `icloud.syncDisabled`. Das hat drei Folgen, die alle
/// erwünscht sind: Ein fehlender Schlüssel bedeutet „alles an", ein später hinzukommender Bereich
/// ist automatisch an, und es braucht nie eine Migration.
///
/// **Geräte-lokal und app-weit** (Nutzerentscheid 2026-09-05): „Ich nutze keine Favoriten" gilt
/// für alle Quellen, aber nicht zwangsläufig für ein zweites Gerät — die Startseite eines Apple TV
/// sieht anders aus als die eines iPhones.
public enum HomeSectionVisibility {
    /// Steigt bei jeder Änderung. Die Startseite hängt ihren Neuaufbau daran.
    public static let revisionKey = "homeSectionVisibilityRevision"

    static let storageKey = "homeSectionsHidden"

    /// Ob ein Bereich erscheinen soll. Ohne gespeicherten Stand: ja.
    public static func isVisible(
        _ section: HomeSection,
        defaults: UserDefaults = .standard
    ) -> Bool {
        !hidden(defaults: defaults).contains(section)
    }

    /// Trend-Reihen folgen ausschließlich ihren eigenen beiden Schaltern. Die Entdecken-Reihen
    /// sind eine unabhängige Inhaltsquelle und dürfen Trends weder freigeben noch sperren.
    ///
    /// B-877: Gerechnet über die effektive Menge — sind Filme und Serien ausgeblendet, gibt es keine
    /// Trend-Reihe, auch wenn ihre eigenen Schalter an stehen.
    public static func allowsTrending(defaults: UserDefaults = .standard) -> Bool {
        let effektiv = ContentSectionVisibility.effectiveHomeSections(
            homeHidden: hidden(defaults: defaults),
            visible: ContentSectionVisibility.visible(defaults: defaults)
        )
        return !effektiv.isSuperset(of: [.trendingMovies, .trendingSeries])
    }

    /// Die ausgeschalteten Bereiche.
    ///
    /// Unbekannte gespeicherte Kennungen werden **ignoriert** statt als Fehler behandelt: Sie
    /// entstehen, wenn ein neuerer App-Stand einen Bereich kannte, den dieser nicht kennt. Ein
    /// Downgrade darf daran nicht scheitern.
    public static func hidden(defaults: UserDefaults = .standard) -> Set<HomeSection> {
        let gespeichert = defaults.stringArray(forKey: storageKey) ?? []
        return Set(gespeichert.compactMap(HomeSection.init(rawValue:)))
    }

    /// Schaltet einen Bereich ein oder aus.
    ///
    /// - Returns: `true`, wenn sich der gespeicherte Stand geändert hat. `false` heißt: nichts
    ///   geschrieben — entweder war es schon so, oder das Reset-Tor hat abgelehnt. Ein stiller
    ///   Erfolg wäre an dieser Stelle eine Lüge, deshalb meldet die Funktion es.
    @discardableResult
    public static func setVisible(
        _ isVisible: Bool,
        for section: HomeSection,
        defaults: UserDefaults = .standard
    ) -> Bool {
        var versteckt = hidden(defaults: defaults)
        let vorher = versteckt
        if isVisible {
            versteckt.remove(section)
        } else {
            versteckt.insert(section)
        }
        guard versteckt != vorher else { return false }
        guard ResetGate.refuse() == nil else { return false }

        // Sortiert speichern: Der Wert ist dadurch stabil vergleichbar, und ein Blick in die
        // Einstellungen liest sich gleich, egal in welcher Reihenfolge geschaltet wurde.
        defaults.set(versteckt.map(\.rawValue).sorted(), forKey: storageKey)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }

    /// Die Einträge eines Bereichs — leer, wenn er ausgeblendet ist.
    ///
    /// **Warum das eine Funktion ist und kein `if` an der Aufrufstelle:** Die Sichtbarkeit muss
    /// EINEN Schnappschuss haben, aus dem sich alles speist — Reihenbau *und* Hintergrundarbeit.
    /// Genau daran ist es beim ersten Anlauf auseinandergelaufen: Die Reihen
    /// waren gefiltert, das Plakat-Laden bekam aber weiterhin die vollen Listen und holte Bilder
    /// für Karten, die niemand sieht. Ein benannter Filter, den beide Wege benutzen, macht dieses
    /// Auseinanderdriften sichtbar statt möglich.
    public static func visibleEntries<T>(
        _ entries: [T],
        for section: HomeSection,
        defaults: UserDefaults = .standard
    ) -> [T] {
        isVisible(section, defaults: defaults) ? entries : []
    }

    /// Die beiden Bereiche, deren Inhalt zusätzlich an der Kategorienauswahl der Quelle hängt.
    ///
    /// Sie sind der Grund, warum die Frage unten einen Parameter braucht: Ein eingeschalteter
    /// Entdecken-Schalter sagt **nicht**, dass die Reihe etwas zeigt.
    static let discoverSections: Set<HomeSection> = [.discoverMovies, .discoverSeries]

    /// Ob die leere Startseite daran liegt, dass **nichts mehr eingeblendet ist**.
    ///
    /// Die Startseite darf leer sein (Nutzerentscheid 2026-09-05) — dann braucht sie aber einen
    /// eigenen, ehrlichen Hinweis statt „Aktualisiere eine Quelle". Beides sind Leerzustände mit
    /// völlig verschiedenen Ursachen, und der falsche Text schickt jemanden auf die falsche Suche.
    ///
    /// **Warum das seit B-797 einen Parameter hat**: Bis dahin genügte
    /// „alle Schalter aus", weil jeder Bereich seinen Inhalt allein aus dem Bestand zog. Die
    /// beiden Entdecken-Bereiche tun das nicht — sie können eingeschaltet sein und trotzdem
    /// nichts zeigen, weil bei der Quelle keine Kategorie gewählt ist. Ein reines Zählen der
    /// ausgeschalteten Bereiche hätte deshalb genau die Nutzer um den richtigen Hinweis
    /// gebracht, die alle fünf älteren Bereiche abgeschaltet haben und nie eine Entdecken-
    /// Kategorie wählten: Für sie ist die Startseite leer geräumt, ihre Entdecken-Schalter
    /// stehen aber auf AN. Vor B-797 bekamen sie den richtigen Hinweis; die Zahl allein hätte
    /// ihn ihnen genommen.
    ///
    /// - Parameter discoverProducedNothing: ob die Entdecken-Reihen tatsächlich nichts
    ///   beigesteuert haben. Der Aufrufer weiß das, diese Ebene nicht — die Kategorienauswahl
    ///   gehört der Quelle, nicht der Sichtbarkeit.
    public static func allHidden(
        discoverProducedNothing: Bool,
        defaults: UserDefaults = .standard
    ) -> Bool {
        // B-877: Zählt die effektive Menge — auch ausgeblendete Inhaltsbereiche räumen die Startseite.
        let versteckt = ContentSectionVisibility.effectiveHomeSections(
            homeHidden: hidden(defaults: defaults),
            visible: ContentSectionVisibility.visible(defaults: defaults)
        )
        let uebrige = Set(HomeSection.allCases).subtracting(discoverSections)
        guard uebrige.isSubset(of: versteckt) else { return false }
        // Entdecken zählt als „nicht eingeblendet", wenn es entweder abgeschaltet ist oder
        // mangels Kategorie ohnehin nichts liefert. Beides sieht auf dem Bildschirm gleich aus.
        return discoverProducedNothing || discoverSections.isSubset(of: versteckt)
    }
}
