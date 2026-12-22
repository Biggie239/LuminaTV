import Foundation
import IPTVModels

/// Die vier Inhaltsbereiche der App, die sich ausblenden lassen (B-877): Start, Filme, Serien,
/// LiveTV. Mehr/Einstellungen und Suche gehören bewusst nicht dazu — sie bleiben immer erreichbar.
///
/// Die Reihenfolge von `allCases` ist die Reihenfolge der Tab-Leiste.
public enum ContentSection: String, CaseIterable, Sendable {
    case home
    case films
    case series
    case liveTV

    /// Die Katalog-Art hinter dem Bereich — `nil` für die Startseite, die selbst keine Art ist.
    public var channelKind: ChannelKind? {
        switch self {
        case .home: nil
        case .films: .vod
        case .series: .series
        case .liveTV: .live
        }
    }

    /// Der Bereich, in dem Einträge dieser Art zu Hause sind.
    public static func section(for kind: ChannelKind) -> ContentSection {
        switch kind {
        case .vod: .films
        case .series: .series
        case .live: .liveTV
        }
    }
}

/// Geräte-lokale Sichtbarkeit der vier Inhaltsbereiche (B-877). Vorbild: `HomeSectionVisibility`.
///
/// **Gespeichert werden nur die ausgeblendeten Bereiche** — ein fehlender Schlüssel heißt „alles
/// sichtbar", unbekannte Werte werden ignoriert. Pro Gerät, nie über iCloud.
///
/// **Invariante: Mindestens einer von Filme, Serien, LiveTV bleibt sichtbar** (Nutzerentscheid
/// 2026-11-14). Start zählt dafür nicht: Start allein hieße leere Startseite und eine Suche ohne
/// Arten. Gehalten an zwei Stellen: `setVisible` lehnt das Ausblenden der letzten sichtbaren Art
/// ab, und `hidden` heilt einen gespeicherten Stand ohne sichtbare Art auf die Werkseinstellung.
/// Kein Leser sieht je eine leere Menge sichtbarer Arten.
public enum ContentSectionVisibility {
    /// Steigt bei jeder Änderung; Oberflächen hängen ihr Nachziehen daran.
    public static let revisionKey = "contentSectionVisibilityRevision"

    public static let storageKey = "contentSectionsHidden"

    /// Die ausgeblendeten Bereiche. Ein Stand, der Filme, Serien und LiveTV ausblendet, gilt als
    /// beschädigt und liest sich als „nichts ausgeblendet".
    public static func hidden(defaults: UserDefaults = .standard) -> Set<ContentSection> {
        let gespeichert = defaults.stringArray(forKey: storageKey) ?? []
        let versteckt = Set(gespeichert.compactMap(ContentSection.init(rawValue:)))
        return kindSections.isSubset(of: versteckt) ? [] : versteckt
    }

    /// Die Bereiche mit einer Katalog-Art — von ihnen muss einer sichtbar bleiben.
    private static let kindSections = Set(ContentSection.allCases.filter { $0.channelKind != nil })

    /// Die sichtbaren Bereiche in Tab-Reihenfolge — nie leer.
    public static func visible(defaults: UserDefaults = .standard) -> [ContentSection] {
        let versteckt = hidden(defaults: defaults)
        return ContentSection.allCases.filter { !versteckt.contains($0) }
    }

    public static func isVisible(
        _ section: ContentSection, defaults: UserDefaults = .standard
    ) -> Bool {
        !hidden(defaults: defaults).contains(section)
    }

    /// Die sichtbaren Katalog-Arten (Filme, Serien, LiveTV) — nie leer.
    public static func visibleKinds(defaults: UserDefaults = .standard) -> [ChannelKind] {
        visible(defaults: defaults).compactMap(\.channelKind)
    }

    /// Der Bereich, in dem die App öffnet: der erste sichtbare in Tab-Reihenfolge.
    public static func landingSection(visible: [ContentSection]) -> ContentSection {
        ContentSection.allCases.first(where: visible.contains) ?? .home
    }

    /// Klemmt einen gewünschten Bereich auf die sichtbaren: ist er sichtbar, bleibt er, sonst
    /// gilt `landingSection`.
    public static func resolve(
        requested: ContentSection, visible: [ContentSection]
    ) -> ContentSection {
        visible.contains(requested) ? requested : landingSection(visible: visible)
    }

    /// Ob der Bereich ausgeblendet werden dürfte — `false`, wenn er die letzte sichtbare Art ist.
    /// Start lässt sich immer ausblenden. Ein bereits ausgeblendeter Bereich lässt sich
    /// „ausblenden" (ändert nichts).
    public static func canHide(
        _ section: ContentSection, defaults: UserDefaults = .standard
    ) -> Bool {
        guard section.channelKind != nil else { return true }
        let sichtbareArten = visible(defaults: defaults).filter { $0.channelKind != nil }
        return sichtbareArten != [section]
    }

    /// Blendet einen Bereich ein oder aus.
    ///
    /// - Returns: `true`, wenn sich der gespeicherte Stand geändert hat. `false`: nichts
    ///   geschrieben — schon so, das Reset-Tor lehnt ab, oder es wäre der letzte sichtbare Bereich.
    @discardableResult
    public static func setVisible(
        _ isVisible: Bool,
        for section: ContentSection,
        defaults: UserDefaults = .standard
    ) -> Bool {
        var versteckt = hidden(defaults: defaults)
        let vorher = versteckt
        if isVisible {
            versteckt.remove(section)
        } else {
            guard canHide(section, defaults: defaults) else { return false }
            versteckt.insert(section)
        }
        guard versteckt != vorher else { return false }
        guard ResetGate.refuse() == nil else { return false }

        defaults.set(versteckt.map(\.rawValue).sorted(), forKey: storageKey)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }

    // MARK: - Startseite

    /// Die Startseiten-Bereiche, die effektiv ausgeblendet sind: die vom Nutzer gewählten plus die,
    /// deren Art ausgeblendet ist. Die Bühne zeigt nur Filme (`.vod`); Weiterschauen und Favoriten
    /// sind gemischt und filtern ihre Einträge stattdessen über `filterByKind`.
    public static func effectiveHomeSections(
        homeHidden: Set<HomeSection>, visible: [ContentSection]
    ) -> Set<HomeSection> {
        var ergebnis = homeHidden
        if !visible.contains(.films) {
            ergebnis.formUnion([.heroStage, .trendingMovies, .discoverMovies])
        }
        if !visible.contains(.series) {
            ergebnis.formUnion([.trendingSeries, .discoverSeries])
        }
        return ergebnis
    }

    /// **Zeigt sich die Start-Bühne im Favoriten-Modus?** (B-979 PR 2, E11) Die Bühne aus den Favoriten richtet
    /// sich nach den sichtbaren Bereichen: Sie erscheint, wenn der Nutzer sie nicht ausgeblendet hat **und** Filme
    /// oder Serien sichtbar sind (Filme aus → nur Serien-Favoriten, Serien aus → nur Film-Favoriten). Die Funktion
    /// `effectiveHomeSections` bleibt unverändert für den Kategorie-Modus: Dort heißt „Filme aus" weiter „keine Bühne".
    public static func showsFavoritesStage(homeHidden: Set<HomeSection>, visible: [ContentSection]) -> Bool {
        !homeHidden.contains(.heroStage) && (visible.contains(.films) || visible.contains(.series))
    }

    /// **Fehlt ein Bereich der Startseite nur, weil seine Art ausgeblendet ist?** (B-877, für das Blatt
    /// „Startseite anpassen".) Seit B-979 PR 2 hängt das bei der Bühne an der gewählten Quelle: Sind die Favoriten
    /// gewählt, bleibt sie mit Serien sichtbar, wenn Filme ausgeblendet sind — der Schalter wirkt dann und darf nicht
    /// abgeblendet werden. Maßgeblich ist die **Wahl**, nicht ob gerade Favoriten da sind (Wahl bleibt gespeichert, E10).
    public static func isHiddenByContentSection(
        _ section: HomeSection, visible: [ContentSection], favoritesStageChosen: Bool
    ) -> Bool {
        if section == .heroStage, favoritesStageChosen {
            return !(visible.contains(.films) || visible.contains(.series))
        }
        return effectiveHomeSections(homeHidden: [], visible: visible).contains(section)
    }

    /// Behält nur Einträge sichtbarer Arten. **Eine Funktion für Reihenbau und Vorwärmen**, damit
    /// beide aus demselben Schnappschuss lesen (Lehre aus B-786).
    public static func filterByKind<T>(
        _ entries: [T], visible: [ContentSection], kind: (T) -> ChannelKind
    ) -> [T] {
        let arten = Set(visible.compactMap(\.channelKind))
        return entries.filter { arten.contains(kind($0)) }
    }

    // MARK: - Suchtexte

    /// Lokalisierungsschlüssel des Suchfeld-Texts — ein fester Schlüssel je Kombination, keine
    /// Wortstücke (Übersetzer brauchen ganze Sätze).
    public static func searchPrompt(kinds: [ChannelKind]) -> String {
        switch Set(kinds) {
        case [.vod, .series, .live]: "Filme, Serien, Sender …"
        case [.vod, .series]: "Filme, Serien …"
        case [.vod, .live]: "Filme, Sender …"
        case [.series, .live]: "Serien, Sender …"
        case [.vod]: "Filme …"
        case [.series]: "Serien …"
        case [.live]: "Sender …"
        default: "Suchen …"
        }
    }

    /// Lokalisierungsschlüssel des Untertitels im Mehr-Hub.
    public static func searchSubtitle(kinds: [ChannelKind]) -> String {
        switch Set(kinds) {
        case [.vod, .series, .live]: "Filme, Serien und Sender finden"
        case [.vod, .series]: "Filme und Serien finden"
        case [.vod, .live]: "Filme und Sender finden"
        case [.series, .live]: "Serien und Sender finden"
        case [.vod]: "Filme finden"
        case [.series]: "Serien finden"
        case [.live]: "Sender finden"
        default: "Inhalte finden"
        }
    }
}
