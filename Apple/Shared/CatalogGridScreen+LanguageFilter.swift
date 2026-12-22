import Foundation
import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVMetadata

// LiveTV nutzt denselben Sprachfilter, aber deutlich größere Kategorien-Bestände. Die Typen
// liegen bei der gemeinsamen Filterlogik, damit beide App-Targets sie ohne eigene Target-Datei
// verwenden können.
struct LiveGroupRow: Identifiable, Hashable, Sendable {
    let sourceID: UUID
    let groupTitle: String?
    let channelCount: Int
    /// B-834: Kategorie trägt einen Stern; die Identität (`id`) bleibt davon unberührt.
    var isFavorite = false
    /// B-876: gesperrt, aber die Sitzung ist offen — Schloss-Symbol und „gesperrt" für VoiceOver.
    var isLocked = false
    /// B-906 PR C: erkannte Erwachsenen-Kategorie laut Gruppenabfrage (`ChannelGroupSummary.isRecognized`).
    var isRecognized = false
    var id: String { "\(sourceID.uuidString)|\(groupTitle ?? "")" }
}

extension LiveGroupRow {
    /// Der einzige Weg von der Gruppenabfrage in die Zeile (Live-Tab und Quellenwechsel).
    init(summary: ChannelGroupSummary) {
        self.init(
            sourceID: summary.sourceID, groupTitle: summary.groupTitle, channelCount: summary.channelCount,
            isFavorite: summary.isFavorite, isLocked: summary.isLocked, isRecognized: summary.isRecognized
        )
    }

    var lockSubject: GroupLockSubject {
        GroupLockSubject(
            key: HiddenGroupKey(sourceID: sourceID, kind: .live, groupTitle: groupTitle), isRecognized: isRecognized
        )
    }
}

struct LiveGroupSection: Identifiable {
    let id: String
    let title: String?
    let rows: [LiveGroupRow]
}

/// Für die Sprachpillen vorbereitete Kategorien-Metadaten. Die Kategorie-Erkennung ist bei
/// großen Listen merklich teuer; sie wird daher einmal beim Laden abseits des UI-Executors
/// aufgebaut, statt bei jedem SwiftUI-Render erneut alle Namen zu durchsuchen (B-547).
struct LiveGroupLanguageIndex: Sendable {
    let availableCodes: [String]
    private let codeByGroupID: [String: String]

    static let empty = LiveGroupLanguageIndex(availableCodes: [], codeByGroupID: [:])

    static func make(for rows: [LiveGroupRow]) -> LiveGroupLanguageIndex {
        var codeByGroupID: [String: String] = [:]
        var counts: [String: Int] = [:]

        for row in rows {
            guard let groupTitle = row.groupTitle,
                  let code = CategoryLanguageTagger.code(forGroupName: groupTitle) else { continue }
            codeByGroupID[row.id] = code
            counts[code, default: 0] += 1
        }

        let availableCodes = counts.keys.sorted {
            let leftCount = counts[$0, default: 0]
            let rightCount = counts[$1, default: 0]
            return leftCount == rightCount ? $0 < $1 : leftCount > rightCount
        }
        return LiveGroupLanguageIndex(availableCodes: availableCodes, codeByGroupID: codeByGroupID)
    }

    func code(for row: LiveGroupRow) -> String? {
        codeByGroupID[row.id]
    }
}

// Sprach-Filter des Katalog-Grids (B-441) — aus `CatalogGridScreen.swift` ausgelagert
// (400-Zeilen-Grenze, ausgelöst durch den B-463-Favoriten-Zähler): reine Ableitungen über
// `groups`/`languageFilter`/`kind`, kein Verhaltensunterschied.
extension CatalogGroupContent {
    var allLanguagesLabel: String { String(localized: "Alle") }

    /// Im aktuellen Bestand vorkommende Codes (aus dem Gruppentitel, kanonisch), nach Häufigkeit
    /// sortiert (B-519). Positionsunabhängige Erkennung über `CategoryLanguageTagger`
    /// (Präfix/Suffix/Mitte, pipe-anhängend, Alias-Tabelle) statt der bisherigen
    /// `TitleSanitizer.languageCode(forGroupName:)` (nur Anfang/Ende, euro-zentrisch).
    var availableLanguages: [String] {
        CategoryLanguageTagger.rankedCodes(forGroupNames: groups.compactMap(\.groupTitle))
    }

    /// Wirksame Sprache: die gemerkte Wahl NUR, wenn sie im aktuellen Bestand angeboten wird —
    /// sonst „Alle" (Zombie-Guard bei Quellen-/Bestandswechsel; rein lesend, kein Zurückschreiben).
    var effectiveLanguage: String {
        availableLanguages.contains(languageFilter) ? languageFilter : ""
    }

    /// Nach der wirksamen Sprache gefilterte Gruppen (leer = alle).
    var filteredGroups: [CatalogGroupRow] {
        if filterPresentation?.appliesFilter == false { return groups }
        // Einmal vor dem Filter lesen: `effectiveLanguage` wertet über `availableLanguages` den
        // ganzen Bestand aus — im Filter-Closure liefe das je Gruppe erneut (quadratisch).
        let language = effectiveLanguage
        guard !language.isEmpty else { return groups }
        return groups.filter { $0.groupTitle.flatMap(CategoryLanguageTagger.code(forGroupName:)) == language }
    }

    var filterPresentation: CatalogFilterPresentation? {
        CatalogFilterPresentation.make(
            options: availableLanguages, allLabel: allLanguagesLabel,
            keepsSingleOptionVisible: kind == .series
        )
    }
    var languageSelection: Binding<String> {
        Binding(
            get: {
                guard let presentation = filterPresentation else { return allLanguagesLabel }
                guard presentation.appliesFilter else { return presentation.selection }
                return effectiveLanguage.isEmpty ? allLanguagesLabel : effectiveLanguage
            },
            set: {
                guard filterPresentation?.appliesFilter == true else { return }
                languageFilter = ($0 == allLanguagesLabel) ? "" : $0
            }
        )
    }

    /// B-876: Die veröffentlichten Daten gelten nur für die Epoche, unter der sie gelesen wurden.
    /// Beim Wieder-Sperren und nach einem Import ist das **synchron** falsch — die Ansicht zeigt dann
    /// nur die neutrale Fläche, ehe irgendein `await` des Neuladens zurückkehrt.
    var isDataPermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch) }

    /// Leert Liste und Zahl; die vorbereitete Erfassung gilt danach für nichts mehr.
    func clearLoadedCatalog() {
        groups = []
        counts.clear()
        preparedIdentity = nil
        hasLockedContent = false
    }

    func loadGroups() async {
        notifyCountStarted()
        loadEpoch += 1
        let lockEpoch = parentalControl.lockEpoch
        let scope = lockEpoch.scope
        // Nicht mehr zulässige Daten werden vor dem ersten `await` verworfen, nicht erst überschrieben.
        if !lockEpoch.permitsData(builtFor: loadedLockEpoch) {
            clearLoadedCatalog()
            loadedLockEpoch = nil
        }
        let epoch = loadEpoch
        let sourceIDs = sources.map(\.id)
        guard !sourceIDs.isEmpty else {
            clearLoadedCatalog()
            loadedLockEpoch = lockEpoch
            isLoading = false
            return
        }
        // B-908 P6-7c-2a: Der Lauf der Zahl (Basis, Fachliches, Sperr-Epoche) wird **einmal** zu Beginn gebildet; das Verlassen der
        // Betriebsart beendet den Wiederholungszustand sofort.
        let run = countRun(lockEpoch: lockEpoch)
        if run?.basis.trigger == nil { countRetry = TitleFavoriteRetry() }
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        // B-876: Der Sperrstand wird auf dem Hauptakteur gelesen, bevor die Abfrage abseits läuft.
        let listing = try? await cache.groupListing(
            sourceIDs: sourceIDs, kind: kind, locks: scope
        )
        if kind == .series {
            SeriesDirectoryHealCoordinator.shared.schedule(
                container: modelContext.container, sourceIDs: sourceIDs
            )
        }
        // Die Zahl gilt nur, wenn ihre Antwort zum aktuellen Lauf gehört (`TitleFavoriteSettle`); ohne Lauf (kein Lesepfad) gilt die alte
        // Prüfung der Kategorien.
        guard let run else {
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, epoch == loadEpoch, lockEpoch == parentalControl.lockEpoch else { return }
            counts.clear()
            return adopt(listing, lockEpoch: lockEpoch)
        }
        switch await resolveCount(run) {
        case .counted(let count, let isBase):
            adoptCount(count, isBase: isBase, run: run)
        case .unchanged:
            keepCountAfterFailure()
        case .skip:
            return
        }
        adopt(listing, lockEpoch: lockEpoch)
    }

    private func adopt(_ listing: ChannelGroupListing?, lockEpoch: ContentLockEpoch) {
        loadedLockEpoch = lockEpoch
        // B-834: Favoriten-Kategorien stehen direkt unter der „Favoriten"-Zeile.
        groups = ChannelCacheRepository.favoritesFirst(listing?.summaries ?? []).map {
            CatalogGroupRow(summary: $0)
        }
        hasLockedContent = listing?.hasLockedContent ?? false
        isLoading = false
    }
}

extension CatalogGroupContent {
    /// B-876: „Gesperrte Inhalte anzeigen" / „Wieder sperren" am Listenende (nur wenn nötig).
    var listFooter: ParentalListFooter? {
        ParentalListFooter.resolve(
            hasLockedContent: hasLockedContent, hasMarkedLocked: groups.contains(where: \.isLocked),
            model: parentalControl
        )
    }

    var emptyState: some View {
        ContentUnavailableView {
            Label(emptyTitle, systemImage: "film.stack")
        } description: {
            Text("Aktualisiere eine Quelle, um Inhalte zu laden.")
        }
    }

    var emptyTitle: LocalizedStringKey { kind == .series ? "Keine Serien" : "Keine Filme" }

    var favoritesRowLabel: some View {
        CatalogCategoryRow(
            title: String(localized: "Favoriten"),
            count: favoriteCount,
            systemImage: "star.fill",
            showsChevron: true
        )
        .accessibilityLabel(Text("Favoriten, \(String(CountedText.entries(favoriteCount)))"))
    }
}
