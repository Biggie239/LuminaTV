import Foundation
import IPTVModels
import IPTVSync

// B-782 — Die Auswahlregel des Plakat-Karussells über den Kategorienlisten Filme und Serien.
//
// Rein und ohne Ansichts-, Netz- oder Datenbankbezug: Töpfe, Reihenfolge, Dublettenregel und die
// drei Leerfälle sind damit ohne Oberfläche prüfbar. Was hier NICHT hingehört, ist alles, was
// wartet — der Katalog-Scan (`RecentAdditionsScanner`), der Trend-Abgleich (`TrendingRailStore`)
// und die Plakat-Auflösung (PR 2). Diese Datei bekommt deren Ergebnisse fertig übergeben.

/// **Eine nichtleere Liste von Fassungen desselben Titels.**
///
/// Der Grund für diesen Typ steht im Plan als harte Regel: Jeder Tipp im Kopf muss auf einer echten
/// Detailseite landen. Ein leeres Ziel wäre ein toter Tipp — und ein leeres Array wäre genau das,
/// was ein achtloser Filter irgendwann erzeugt. Als eigener Typ mit fehlbarem Konstruktor kann es
/// gar nicht erst entstehen: Wer filtert, bekommt `nil` und muss den Kandidaten fallen lassen.
public struct CatalogHeroVersions<Item: Sendable & Equatable>: Sendable, Equatable {
    public let first: Item
    /// Weitere Fassungen desselben Titels — leer im Regelfall.
    public let others: [Item]

    public var all: [Item] { [first] + others }

    /// Mehr als eine Fassung heißt: Der Tipp öffnet das Auswahlblatt „Welche Fassung?" statt direkt
    /// der Detailseite (Bestand aus B-780).
    public var hasMultipleVersions: Bool { !others.isEmpty }

    public init?(_ items: [Item]) {
        guard let first = items.first else { return nil }
        self.first = first
        self.others = Array(items.dropFirst())
    }
}

/// Dauerhaft ablegbar, sobald die Fassungen es sind (Katalog-Kopf als Datei, B-782). Die
/// Dekodierung kann keine leere Liste erzeugen: `first` ist nicht optional.
extension CatalogHeroVersions: Codable where Item: Codable {}

/// **Wohin ein Slide führt.** Drei Fälle, dieselbe Dreiteilung wie `TrendingResolution` — und
/// bewusst OHNE dessen vierten Fall `.miss`: Ein Fehltreffer ist als Slide-Ziel nicht
/// konstruierbar. Das ist die Typ-Ebene der Zusage „kein toter Tipp", keine Laufzeitprüfung.
public enum CatalogHeroTarget: Sendable, Equatable, Codable {
    case movie(CatalogHeroVersions<CachedChannelSnapshot>)
    case xtreamSeries(CatalogHeroVersions<CachedChannelSnapshot>)
    case m3uSeries(CatalogHeroVersions<CachedSeriesSnapshot>)

    /// Identität des Ziels — die der ERSTEN Fassung. Sie trägt zugleich die Dublettenerkennung
    /// zwischen den Töpfen.
    var primaryIdentity: String {
        switch self {
        case let .movie(versions), let .xtreamSeries(versions): versions.first.id
        case let .m3uSeries(versions): versions.first.id
        }
    }

    /// **Die ADRESSEN aller Fassungen dieses Ziels — ohne Gruppe.** Sie tragen die
    /// Dublettenerkennung, und zwar in beide Richtungen: Ein Trend-Treffer kann drei Fassungen
    /// bündeln, von denen der Neuzugangs-Scan eine einzeln liefert; und eine M3U-Playlist führt
    /// denselben Titel gern in mehreren Gruppen. Beides ist derselbe Film und bekommt einen Platz.
    ///
    /// **Bewusst nicht `snapshot.id`**: Der trägt bei Serien die Gruppe mit
    /// und bei Kanälen zufällig nicht. Eine Dublettenregel, die davon abhängt, ob ein fremder
    /// Bezeichner gerade ein Feld weglässt, bricht beim nächsten Anfassen jenes Bezeichners still.
    /// Hier steht ausdrücklich, was gemeint ist: dieselbe Stream-Adresse bzw. derselbe
    /// Serienschlüssel ist derselbe Titel, gleichgültig in welcher Kategorie er hängt.
    var addressIdentities: [String] {
        switch self {
        case let .movie(versions), let .xtreamSeries(versions):
            versions.all.map { "\($0.sourceID?.uuidString ?? "-")/\($0.kind.rawValue)/\($0.streamID)" }
        case let .m3uSeries(versions):
            versions.all.map { "\($0.sourceID?.uuidString ?? "-")/series/\($0.seriesKey)" }
        }
    }
}

/// **Aus welchem Topf ein Slide stammt** (Plan Abschnitt 4.1). Reist bis in die Anzeige mit, weil
/// die Geräteabnahme genau diese Verteilung misst (Plan 10.3) — sie entscheidet, ob die größere
/// TMDB-Beliebtheitsliste nachgerüstet wird. Ein Etikett am Bildschirm wird daraus ausdrücklich
/// **nicht**: Der Kopf sagt nirgends „neu" oder „beliebt".
public enum CatalogHeroPot: Int, Sendable, Comparable, CaseIterable, Codable {
    /// Neu UND in der Wochen-Trendliste — die eigentlich gemeinte Schnittmenge.
    case recentAndPopular = 1
    /// Neu, aber nicht in der Trendliste — der „Neu bei dir"-Kopf.
    case recent = 2
    /// In der Trendliste, aber nicht neu.
    case popular = 3
    /// Die neuesten des Katalogs außerhalb des Fensters — damit der Kopf nie leer ist.
    case newest = 4

    public static func < (lhs: CatalogHeroPot, rhs: CatalogHeroPot) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Ein Trend-Eintrag mit seinem bereits aufgelösten Katalog-Ergebnis, in Rangfolge der Liste.
public struct CatalogHeroTrendMatch: Sendable {
    public let entry: TrendingEntry
    public let resolution: TrendingResolution

    public init(entry: TrendingEntry, resolution: TrendingResolution) {
        self.entry = entry
        self.resolution = resolution
    }
}

/// Ein Anwärter auf einen Kopfplatz — fertig aufgelöst, aber noch ohne Plakat.
public struct CatalogHeroCandidate: Sendable, Equatable, Identifiable {
    public let target: CatalogHeroTarget
    /// Roher Katalog- bzw. Trend-Titel. Die Anzeige-Kürzung (`TitleSanitizer`) bleibt der
    /// Aufrufstelle überlassen — dieselbe Aufteilung wie bei den Trend-Karten aus B-780, wo ein
    /// echter TMDB-Titel vom Anbieter-Sanitizer beschnitten worden wäre.
    public let title: String
    /// Kategorie der ersten Fassung — der Untertitel des Kopfes, wenn keine TMDB-Angaben vorliegen.
    public let groupTitle: String?
    public let pot: CatalogHeroPot
    /// Der Trend-Eintrag, falls dieser Kandidat aus der Liste stammt: Er trägt Plakat, Beschreibung,
    /// Jahr und Wertung bereits bei sich und kostet damit keinen einzigen Nachschlag.
    public let trendEntry: TrendingEntry?
    /// Das Datum, das über „neu" entschieden hat (`CachedChannel.newBadgeDate`-Regel) — `nil`, wenn
    /// die Quelle für diesen Titel keines kennt.
    public let newBadgeDate: Date?

    public var id: String { target.primaryIdentity }
}

/// Ein fertiger Kopfplatz.
public struct CatalogHeroSlide: Sendable, Equatable, Identifiable {
    public let candidate: CatalogHeroCandidate
    /// **`nil` ist der ausdrückliche Ausnahmefall** (Plan 4.4 Nr. 5): Sind ALLE Kandidaten
    /// plakatlos, zeigt der Kopf lieber eine typografische Fläche als gar nichts. Im Regelfall —
    /// sobald irgendein Kandidat ein Plakat hat — trägt jeder Slide eines.
    public let posterURL: String?

    public var id: String { candidate.id }
}

/// Intern statt dateiprivat: `CatalogHeroStoredCheck` prüft die Kategorie jeder Fassung (B-980).
protocol CatalogHeroGroupTitle: Sendable, Equatable {
    var groupTitle: String? { get }
}

extension CachedChannelSnapshot: CatalogHeroGroupTitle {}
extension CachedSeriesSnapshot: CatalogHeroGroupTitle {}

/// **Die Auswahlregel des Katalog-Kopfes** (B-782, Plan Abschnitt 4).
public enum CatalogHeroSelection {
    /// Fenster „zuletzt hinzugekommen" — 30 Tage. Die Regel selbst liegt in `CatalogRecency`
    /// (IPTVSync), weil der Neuzugangs-Scan sie für seine Reihenfolge ebenfalls braucht; hier steht
    /// sie nur als benannter Zugang, damit die Auswahlregel ihre eigene Konstante nennen kann.
    public static var recentWindow: TimeInterval { CatalogRecency.window }

    /// Bis zu zehn Plätze (Nutzerentscheid 2026-09-22). Die Bühne zeigt weiter fünf Karten;
    /// der Rest parkt für den Umlauf. Die Startseiten-Bühne hat ihre eigene Sechs und ist
    /// davon nicht betroffen.
    public static let slideLimit = 10

    /// Wie viele Kandidaten die Rangfolge höchstens für „Alle“ zurückgibt. Mehr als die sechs
    /// Plätze, weil zwischen Kandidat und Slide noch die Plakat-Auflösung liegt und ein
    /// plakatloser Kandidat fällt. Der Aufrufer arbeitet die Liste der Reihe nach ab, statt für
    /// alle Plakate zu holen.
    public static let candidateLimit = 24

    /// Zusätzliche Kandidaten je erkannter Sprachmarke, hinter der Spitze.
    /// Die Sprachpille liest sie nicht: die Bühne zeigt immer dieselbe Spitze.
    public static let perLanguageCandidateLimit = slideLimit

    // MARK: - Rangfolge

    /// Baut die Kandidatenliste in fester Topfreihenfolge (Plan 4.1).
    ///
    /// - Parameter trending: die aufgelösten Trend-Einträge **in Rangfolge der Liste**. Die
    ///   Reihenfolge IST der Rang; ein eigenes Rangfeld gibt es bewusst nicht (`TrendingEntry`).
    /// - Parameter recent: die neuesten Titel des Katalogs, neueste zuerst
    ///   (`RecentAdditionsScanner`).
    /// - Parameter isGroupHidden: die vom NUTZER ausgeblendeten Gruppen. Der Filter greift hier,
    ///   beim Bauen — nicht beim Tippen: Ein nur in einer ausgeblendeten Gruppe vorhandener Titel
    ///   wäre sonst ein toter Tipp. Der Katalog-Scan selbst kennt ihn absichtlich nicht, damit ein
    ///   Ausblenden keinen neuen Scan auslöst.
    public static func rank(
        trending: [CatalogHeroTrendMatch],
        recent: RecentCatalogAdditions,
        isGroupHidden: (String?) -> Bool,
        now: Date = .now,
        limit: Int = candidateLimit,
        perLanguageLimit: Int = perLanguageCandidateLimit,
        preferredGroupTitles: [String?] = [],
        bundleKeys: [String: String] = [:]
    ) -> [CatalogHeroCandidate] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var pots: [CatalogHeroPot: [CatalogHeroCandidate]] = [:]

        for match in trending {
            guard let resolved = target(for: match.resolution, isGroupHidden: isGroupHidden) else { continue }
            let target = preferring(preferredGroupTitles, on: resolved)
            let date = newBadgeDate(of: target)
            let pot: CatalogHeroPot = CatalogRecency.isRecent(date, now: now) ? .recentAndPopular : .popular
            append(
                CatalogHeroCandidate(
                    target: target,
                    // Der Trend-Titel ist die bessere Anzeige: Er steht in der Inhaltssprache und
                    // trägt keine Anbieter-Verzierungen („DE| … 4K").
                    title: match.entry.title,
                    groupTitle: groupTitle(of: target),
                    pot: pot,
                    trendEntry: match.entry,
                    newBadgeDate: date
                ),
                to: &pots, seen: &seen
            )
        }

        for target in recentTargets(recent, isGroupHidden: isGroupHidden, bundleKeys: bundleKeys) {
            let date = newBadgeDate(of: target)
            let pot: CatalogHeroPot = CatalogRecency.isRecent(date, now: now) ? .recent : .newest
            append(
                CatalogHeroCandidate(
                    target: target,
                    title: displayTitle(of: target),
                    groupTitle: groupTitle(of: target),
                    pot: pot,
                    trendEntry: nil,
                    newBadgeDate: date
                ),
                to: &pots, seen: &seen
            )
        }

        // Die Töpfe in fester Reihenfolge leeren. Innerhalb eines Topfes bleibt die
        // Eingangsreihenfolge stehen — Trend-Rang für 1 und 3, „neueste zuerst" für 2 und 4.
        let ordered = CatalogHeroPot.allCases.sorted().flatMap { pots[$0] ?? [] }
        return withLanguageCoverage(ordered, primaryLimit: limit, perLanguageLimit: perLanguageLimit)
    }

    /// „Alle“ behält die ersten `primaryLimit` Kandidaten in der bisherigen Reihenfolge. Darüber
    /// hinaus bleibt je erkannter Sprachmarke Platz, damit eine Pille nicht auf einer leeren Bühne
    /// landet, nur weil die Spitze einer anderen Sprache gehört.
    ///
    /// Ohne Marke (`nil`) zählt ein Kandidat nur zum Primärdeckel — er ist für jede Pille sichtbar
    /// und braucht keine eigene Reserve. `perLanguageLimit == 0` ist der harte Deckel von früher.
    static func withLanguageCoverage(
        _ ordered: [CatalogHeroCandidate],
        primaryLimit: Int,
        perLanguageLimit: Int
    ) -> [CatalogHeroCandidate] {
        guard primaryLimit > 0 else { return [] }
        guard perLanguageLimit > 0 else { return Array(ordered.prefix(primaryLimit)) }
        var selected: [CatalogHeroCandidate] = []
        var primaryCount = 0
        var languageCounts: [String: Int] = [:]
        for candidate in ordered {
            let code = languageCode(forGroupTitle: candidate.groupTitle)
            let withinPrimary = primaryCount < primaryLimit
            let withinLanguage = code.map { (languageCounts[$0] ?? 0) < perLanguageLimit } ?? false
            guard withinPrimary || withinLanguage else { continue }
            selected.append(candidate)
            if withinPrimary { primaryCount += 1 }
            if let code { languageCounts[code, default: 0] += 1 }
        }
        return selected
    }

    /// Start-Kategorien nach vorn, sonst der Gruppentitel selbst. Dieselbe Fassung auf jedem
    /// Gerät — die Datenbank sagt die Reihenfolge der Fassungen nicht zu.
    private static func preferring(
        _ groupTitles: [String?], on target: CatalogHeroTarget
    ) -> CatalogHeroTarget {
        guard !groupTitles.isEmpty else { return target }
        switch target {
        case let .movie(versions):
            return CatalogHeroVersions(ordered(versions.all, preferring: groupTitles))
                .map(CatalogHeroTarget.movie) ?? target
        case let .xtreamSeries(versions):
            return CatalogHeroVersions(ordered(versions.all, preferring: groupTitles))
                .map(CatalogHeroTarget.xtreamSeries) ?? target
        case let .m3uSeries(versions):
            return CatalogHeroVersions(ordered(versions.all, preferring: groupTitles))
                .map(CatalogHeroTarget.m3uSeries) ?? target
        }
    }

    private static func ordered<Item>(
        _ items: [Item], preferring groupTitles: [String?]
    ) -> [Item] where Item: CatalogHeroGroupTitle {
        items.enumerated().sorted { lhs, rhs in
            let left = preferenceRank(lhs.element.groupTitle, in: groupTitles)
            let right = preferenceRank(rhs.element.groupTitle, in: groupTitles)
            if left != right { return left < right }
            let leftName = foldedGroupTitle(lhs.element.groupTitle) ?? ""
            let rightName = foldedGroupTitle(rhs.element.groupTitle) ?? ""
            if leftName != rightName { return leftName < rightName }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func preferenceRank(_ groupTitle: String?, in preferred: [String?]) -> Int {
        let folded = foldedGroupTitle(groupTitle)
        if let index = preferred.firstIndex(where: { foldedGroupTitle($0) == folded }) {
            return index
        }
        return preferred.count
    }

    private static func foldedGroupTitle(_ groupTitle: String?) -> String? {
        groupTitle.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Kanonische Sprachmarke der Kategorie, sonst `nil` (der Titel bleibt bei jeder Pille stehen).
    public static func languageCode(forGroupTitle groupTitle: String?) -> String? {
        groupTitle.flatMap(CategoryLanguageTagger.code(forGroupName:))
    }

    /// Alle Kategorien der Fassungen, leere Alt-Titel ausgelassen. Die Anzeige nennt nur die erste;
    /// die Pille muss die übrigen sehen, sonst verschwindet ein Titel, der auch deutsch vorliegt.
    public static func groupTitles(of target: CatalogHeroTarget) -> [String] {
        let raw: [String?] = switch target {
        case let .movie(versions), let .xtreamSeries(versions):
            versions.all.map(\.groupTitle)
        case let .m3uSeries(versions):
            versions.all.map(\.groupTitle)
        }
        return raw.compactMap { $0.flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Ob ein Kopfplatz unter der Pille `languageCode` sichtbar bleibt.
    ///
    /// Leerer Code heißt „Alle“. Keine einzige Fassung trägt eine Marke → der Platz bleibt, wie
    /// bei den Kategorienzeilen. Sonst genügt eine Fassung in der gewählten Sprache.
    public static func matchesLanguageFilter(_ languageCode: String, groupTitles: [String]) -> Bool {
        guard !languageCode.isEmpty else { return true }
        let codes = groupTitles.compactMap(CategoryLanguageTagger.code(forGroupName:))
        if codes.isEmpty { return true }
        return codes.contains(languageCode)
    }

    /// **Ein Titel, ein Platz — und die Reihenfolge entscheidet, WELCHE Fassung**.
    /// Die Kandidaten kommen bereits gruppengefiltert hier an; das erste Vorkommen einer
    /// Adresse ist damit die beste **sichtbare** Fassung. Genau deshalb steht diese Reduktion hier
    /// und nicht im Scan: Vor dem Nutzerfilter angewandt, hätte eine ausgeblendete Gewinnerzeile
    /// eine sichtbare Zweitfassung mitgerissen.
    private static func append(
        _ candidate: CatalogHeroCandidate,
        to pots: inout [CatalogHeroPot: [CatalogHeroCandidate]],
        seen: inout Set<String>
    ) {
        let addresses = candidate.target.addressIdentities
        guard !addresses.contains(where: seen.contains) else { return }
        seen.formUnion(addresses)
        pots[candidate.pot, default: []].append(candidate)
    }

    // MARK: - Slides

    /// Füllt die Plätze aus der Rangfolge, bis `limit` erreicht ist. Ein Kandidat ohne Plakat fällt,
    /// der nächste rückt nach (Plan 4.4 Nr. 5).
    ///
    /// **Der Ausnahmefall bleibt sichtbar:** Hat kein einziger Kandidat ein Plakat, gibt es GENAU
    /// EINEN Slide ohne Plakat statt eines leeren Kopfes — einer, weil eine Rotation zwischen
    /// gleich aussehenden typografischen Flächen sinnlos wäre.
    ///
    /// - Parameter posterURL: liefert die bereits aufgelöste Plakatadresse eines Kandidaten oder
    ///   `nil`. Synchron und ohne Seiteneffekt: Das Warten (TMDB-Suche, Drossel, Fehltreffer-Memo)
    ///   erledigt der Aufrufer VOR diesem Aufruf, der Reihe nach über die Rangfolge.
    public static func slides(
        from candidates: [CatalogHeroCandidate],
        limit: Int = slideLimit,
        posterURL: (CatalogHeroCandidate) -> String?
    ) -> [CatalogHeroSlide] {
        guard limit > 0 else { return [] }
        var slides: [CatalogHeroSlide] = []
        for candidate in candidates {
            guard let url = posterURL(candidate) else { continue }
            slides.append(CatalogHeroSlide(candidate: candidate, posterURL: url))
            if slides.count == limit { break }
        }
        if slides.isEmpty, let first = candidates.first {
            return [CatalogHeroSlide(candidate: first, posterURL: nil)]
        }
        return slides
    }

    // MARK: - Ziele

    /// `TrendingResolution` → Kopf-Ziel. `nil` heißt „taugt nicht als Slide": ein Fehltreffer oder
    /// ein Titel, der nur noch in ausgeblendeten Gruppen liegt.
    private static func target(
        for resolution: TrendingResolution, isGroupHidden: (String?) -> Bool
    ) -> CatalogHeroTarget? {
        switch resolution {
        case .miss:
            return nil
        case let .movie(snapshots):
            return CatalogHeroVersions(visible(snapshots, isGroupHidden: isGroupHidden)).map(CatalogHeroTarget.movie)
        case let .xtreamSeries(snapshots):
            return CatalogHeroVersions(visible(snapshots, isGroupHidden: isGroupHidden))
                .map(CatalogHeroTarget.xtreamSeries)
        case let .m3uSeries(snapshots):
            return CatalogHeroVersions(visible(snapshots, isGroupHidden: isGroupHidden))
                .map(CatalogHeroTarget.m3uSeries)
        }
    }

    /// Neuzugänge → Kopf-Ziele. **Erst die ausgeblendeten Gruppen filtern, danach bündeln** (B-908 P6-5, Plan §30.b E):
    /// Zeilen gleicher Kennung (`bundleKeys`, Schlüssel ist die `id` des Schnappschusses) werden zu **einem** Ziel mit
    /// mehreren Fassungen, an der Stelle der neuesten. Eine ausgeblendete Zeile verbraucht keine Kennung und steht in
    /// keinem Ziel. Ohne Kennung (leer, fehlend) ist jede Zeile für sich ein Titel — wie bisher.
    private static func recentTargets(
        _ recent: RecentCatalogAdditions, isGroupHidden: (String?) -> Bool, bundleKeys: [String: String]
    ) -> [CatalogHeroTarget] {
        switch recent {
        case let .movies(rows):
            bundled(visible(rows, isGroupHidden: isGroupHidden), keys: bundleKeys, id: \.id, address: Self.address)
                .compactMap { CatalogHeroVersions($0).map(CatalogHeroTarget.movie) }
        case let .xtreamSeries(rows):
            bundled(visible(rows, isGroupHidden: isGroupHidden), keys: bundleKeys, id: \.id, address: Self.address)
                .compactMap { CatalogHeroVersions($0).map(CatalogHeroTarget.xtreamSeries) }
        case let .m3uSeries(rows):
            bundled(visible(rows, isGroupHidden: isGroupHidden), keys: bundleKeys, id: \.id, address: Self.address)
                .compactMap { CatalogHeroVersions($0).map(CatalogHeroTarget.m3uSeries) }
        }
    }

    private static func address(_ row: CachedChannelSnapshot) -> String {
        "\(row.sourceID?.uuidString ?? "-")/\(row.kind.rawValue)/\(row.streamID)"
    }

    private static func address(_ row: CachedSeriesSnapshot) -> String {
        "\(row.sourceID?.uuidString ?? "-")/series/\(row.seriesKey)"
    }

    /// Gruppiert nach Kennung; die Gruppen stehen an der Stelle ihres ersten (neuesten) Mitglieds, die Mitglieder in der
    /// Eingangsreihenfolge. Zeilen ohne Kennung bleiben einzeln. **Eine Adresse steht in einer Gruppe nur einmal** (dieselbe
    /// Stream-Adresse in mehreren sichtbaren Gruppen ist eine Fassung, die erste Zeile gewinnt wie in `append`).
    ///
    /// **Grenze:** Gebündelt wird nur, was der Scan geliefert hat (höchstens `candidateLimit` plus Sprachreserve). Eine ältere
    /// Fassung desselben Titels außerhalb dieser Kandidaten bleibt unsichtbar; hier wird nicht titelweit gebündelt.
    private static func bundled<Item>(
        _ items: [Item], keys: [String: String], id: (Item) -> String, address: (Item) -> String
    ) -> [[Item]] {
        var groups: [[Item]] = []
        var position: [String: Int] = [:]
        var addresses: [Set<String>] = []
        for item in items {
            guard let key = keys[id(item)], !key.isEmpty else {
                groups.append([item])
                addresses.append([address(item)])
                continue
            }
            if let index = position[key] {
                if addresses[index].insert(address(item)).inserted { groups[index].append(item) }
            } else {
                position[key] = groups.count
                groups.append([item])
                addresses.append([address(item)])
            }
        }
        return groups
    }

    private static func visible(
        _ snapshots: [CachedChannelSnapshot], isGroupHidden: (String?) -> Bool
    ) -> [CachedChannelSnapshot] {
        snapshots.filter { !isGroupHidden($0.groupTitle) }
    }

    private static func visible(
        _ snapshots: [CachedSeriesSnapshot], isGroupHidden: (String?) -> Bool
    ) -> [CachedSeriesSnapshot] {
        snapshots.filter { !isGroupHidden($0.groupTitle) }
    }

    private static func newBadgeDate(of target: CatalogHeroTarget) -> Date? {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions):
            // Bei mehreren Fassungen entscheidet die JÜNGSTE: Der Titel ist im Katalog, seit die
            // erste Fassung da war — aber „neu" fühlt sich an der zuletzt hinzugekommenen fest.
            // `compactMap` lässt undatierte Fassungen raus; sind alle undatiert, ist es `nil`.
            return versions.all.compactMap(\.newBadgeDate).max()
        case let .m3uSeries(versions):
            return versions.all.compactMap(\.firstSeenAt).max()
        }
    }

    private static func groupTitle(of target: CatalogHeroTarget) -> String? {
        let raw: String? = switch target {
        case let .movie(versions), let .xtreamSeries(versions): versions.first.groupTitle
        case let .m3uSeries(versions): versions.first.groupTitle
        }
        // Der leere Alt-Titel ist derselbe „Ohne Gruppe"-Eimer wie `nil` (Muster
        // `foldedGroupTitle`) — als leerer Untertitel sähe er wie ein Anzeigefehler aus.
        return raw.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func displayTitle(of target: CatalogHeroTarget) -> String {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions): versions.first.name
        case let .m3uSeries(versions): versions.first.displayTitle
        }
    }
}
