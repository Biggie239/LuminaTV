import os
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// **Die Sprungmechanik des Filme-/Serien-Rasters** — Fensterplan, Sprung, Rückwärts-Nachladen und
/// Buchstaben-Index.
///
/// **Warum plattformneutral (B-745).** Dieser Code wohnte in `Apple/tvOS/…+TVLayout.swift`, weil
/// bisher nur die Apple TV eine A–Z-Leiste hatte. Inhaltlich ist daran nichts tvOS-spezifisch: Es
/// geht um „welchen Ausschnitt einer sortierten Liste lade ich, und an welcher Zeile richte ich
/// aus". Die iOS-Leiste braucht genau dasselbe. Plattformspezifisch bleibt allein die Leiste als
/// Bedienelement — Fokus auf dem Fernseher, Finger auf dem Telefon.
///
/// **Stand dieses Schritts:** reine Verschiebung. Auf iOS ruft noch nichts `jump(to:)` auf, es gibt
/// dort keine Leiste; das Verhalten ist unverändert. Der bestehende `loadInitial`/`loadMore`-Pfad
/// (B-524-Vertrag) ist wie bisher nicht angefasst — dies bleibt der zusätzliche Pfad daneben, der
/// `fetchPage` wiederverwendet statt es zu duplizieren.
extension CatalogGroupGridScreen {
    /// Buchstaben-Klick: spiegelt `loadInitial()` (Epoche hoch, `channels = []`, derselbe
    /// `fetchPage`-Aufruf), startet das Fenster aber EINE SEITE VOR dem Sprungziel —
    /// `loadInitial()` selbst bleibt unangetastet (B-524-Vorgabe), dies ist der „zusätzliche Pfad
    /// daneben" (Muster `sortMenu`-Button → `.onChange(of: sortRaw)` → `Task { await loadInitial() }`).
    ///
    /// **B-724: Warum das Fenster nicht mehr am Ziel beginnt.** Begründung und Messung in
    /// `JumpWindowPlan`. Kurz: Begann es am Ziel, war die oberste geladene Karte zugleich die
    /// angesehene — und der Rückwärts-Auslöser in `jumpCardHooks` traf nach JEDEM Sprung sofort
    /// zu. Am Gerät landete der Sprung dadurch fast immer am Listenanfang.
    ///
    /// Zwei Seiten werden bewusst NACHEINANDER geholt statt in einem größeren Fetch: `fetchPage`
    /// bleibt damit unverändert (B-524-Vertrag), und die Promo-Skip-Schleife darin behält ihre
    /// Bedeutung je Seite.
    func jump(to letter: AlphabetJumpIndex.Letter) {
        loadEpoch += 1
        let epoch = loadEpoch
        isLoadingInitial = true
        isLoadingMore = false
        channels = []
        // `absoluteOffsets` synchron mit `channels` zurücksetzen — `fetchPage`s eigener
        // Epochen-Check würde das zwar ebenfalls tun, aber `jump(to:)` startet den Fetch über einen
        // eigenständigen `Task { }` (kein synchroner Suspension-freier Übergang wie bei
        // `loadInitial()`); ohne diesen expliziten Reset könnte ein Zwischen-Frame `channels = []`
        // mit noch-altem `absoluteOffsets` rendern.
        absoluteOffsets = []
        let windowStart = JumpWindowPlan.windowStart(target: letter.offset, pageSize: pageSize)
        offset = windowStart
        reachedEnd = false
        jumpWindow.baseOffset = windowStart
        jumpWindow.isLoadingPrevious = false
        jumpVisibilityTracker.visibleAbsoluteOffsets = []
        jumpAnchorID = nil
        Task {
            await fetchPage(epoch: epoch)
            guard epoch == loadEpoch else { return }
            // Die zweite Seite enthält das Ziel. Sie entfällt nur, wenn das Fenster ohnehin am
            // Listenanfang beginnt (Sprung auf den ersten Buchstaben) oder die Liste schon zu Ende ist.
            if windowStart < letter.offset, !reachedEnd {
                await fetchPage(epoch: epoch)
                guard epoch == loadEpoch else { return }
            }
            isLoadingInitial = false
            // Kein `withAnimation`: Ein gesetzter Sprunganker springt hart. Das ist zugleich das
            // richtige Verhalten bei aktiviertem „Bewegung reduzieren".
            jumpAnchorID = jumpAnchorRowID(target: letter.offset)
        }
    }

    /// `ForEach`-Identität der Ankerzeile — muss exakt `CatalogChannelIndexedRow.id` treffen
    /// (`"<absoluterOffset>|<channel.id>"`, s. dortige Typ-Doku), sonst findet die ScrollView
    /// nichts und der Sprung bliebe wirkungslos.
    private func jumpAnchorRowID(target: Int) -> String? {
        guard let index = JumpWindowPlan.anchorIndex(absoluteOffsets: absoluteOffsets, target: target),
              index < channels.count else { return nil }
        return "\(absoluteOffsets[index])|\(channels[index].id)"
    }

    /// Rückwärts-Nachladen (Spec-Risiko „heikelste Mechanik"): gespiegeltes `loadMore()`, Richtung
    /// umgedreht — `fetchPreviousPage` holt die Seite VOR `baseOffset` und stellt sie vor
    /// `channels`. No-op ohne vorherigen Sprung (`baseOffset == 0`).
    func loadPrevious() async {
        guard !jumpWindow.isLoadingPrevious, jumpWindow.baseOffset > 0 else { return }
        let epoch = loadEpoch
        jumpWindow.isLoadingPrevious = true
        await fetchPreviousPage(epoch: epoch)
        guard epoch == loadEpoch else { return }
        jumpWindow.isLoadingPrevious = false
    }

    private func fetchPreviousPage(epoch: Int) async {
        let container = modelContext.container
        let sourceID = sourceID
        let kind = kind
        let groupTitle = groupTitle
        let sort = sort
        // Promo-Skip-Schleife wie `fetchPage`, nur rückwärts: eine reine Promo-Seite läuft NICHT
        // ins Leere, sondern probiert die Seite noch weiter davor.
        while true {
            guard jumpWindow.baseOffset > 0 else { return }
            let pageStart = max(0, jumpWindow.baseOffset - pageSize)
            let requestedCount = jumpWindow.baseOffset - pageStart
            let result = try? await CatalogBackgroundRead.cache(container) {
                try await $0.channels(
                    sourceID: sourceID, kind: kind, groupTitle: groupTitle,
                    limit: requestedCount, offset: pageStart, sort: sort
                )
            }
            // Epochen-Guard NACH dem `await`, VOR jeder Mutation (Muster `fetchPage`).
            guard epoch == loadEpoch else { return }
            // B-633: Nur eine tatsächlich leere Seite markiert den Gruppenanfang. Ein
            // fehlgeschlagener Read lässt den Sprunganker stehen, sodass ein späterer Fokuswechsel
            // denselben Bereich erneut laden kann.
            guard let page = result else { return }
            guard !page.isEmpty else {
                jumpWindow.baseOffset = 0
                return
            }
            // VOR dem Filter enumerieren, damit jede sichtbare
            // Zeile ihren wahren Katalog-Offset (`pageStart + rawIndex`) behält — Promo-Lücken
            // verschieben sonst die Zuordnung für ALLE bereits gerenderten Zeilen (Szenario: 2
            // Promo-Titel in dieser Seite → `visible.count` 148 statt 150 angefragter Zeilen;
            // `baseOffset + localIndex` würde für jede bestehende Karte um 2 danebenliegen).
            let indexedVisible = page.enumerated().compactMap { raw -> (offset: Int, channel: CachedChannelSnapshot)? in
                guard ChannelTitleFilter.isVisibleChannelTitle(raw.element.name) else { return nil }
                return (pageStart + raw.offset, raw.element)
            }
            let store = artworkLoaderProvider.sharedArtworkStore
            await cardFaces.hold(indexedVisible.map(\.channel), store: store) { epoch == loadEpoch }
            guard epoch == loadEpoch else { return }
            channels.insert(contentsOf: indexedVisible.map(\.channel), at: 0)
            absoluteOffsets.insert(contentsOf: indexedVisible.map(\.offset), at: 0)
            jumpWindow.baseOffset = pageStart
            if pageStart == 0 || !indexedVisible.isEmpty { return }
        }
    }

    /// Nach JEDEM `loadInitial()`-ODER-`jump(to:)`-Abschluss angestoßen (beide setzen
    /// `isLoadingInitial` kurz auf `true`, s. `body`). Der (Sortierung, Import-Stand)-Schlüssel
    /// unterscheidet die Fälle: ein Sprung ändert weder `sortRaw` noch `loadedCompletionCount` —
    /// bleibt hier ein No-op. Nur eine ECHTE `loadInitial()`-Ladung (Ersteinstieg, Sortier-/Import-
    /// Wechsel) setzt das Fenster zurück und baut den Index neu (Spec „bei Wechsel invalidiert/neu").
    func syncJumpStateAfterLoad() {
        let key = "\(sortRaw)|\(loadedCompletionCount)"
        guard key != jumpWindow.lastBuildKey else { return }
        jumpWindow.lastBuildKey = key
        jumpWindow.baseOffset = 0
        jumpVisibilityTracker.visibleAbsoluteOffsets = []
        jumpWindow.letters = []
        // B-724: Der Sprunganker gehört zum verworfenen Fenster. Bliebe er stehen, könnte eine
        // zufällig wiederkehrende Zeilen-Identität im frischen Null-Fenster einen Geister-Scroll
        // auslösen — der Nutzer landete nach einem Import mitten in der Liste statt oben.
        jumpAnchorID = nil
        // Ohne bekannten Gesamtzähler (Home-Entdecken-Rail, s. `channelCount`-Typ-Doku) fehlt die
        // verlässliche `totalCount` für die Binärsuche — Rail bleibt dort konsequent aus, wie schon
        // der Header-Zähler.
        guard sort == .nameAsc, let channelCount, channelCount > 0 else { return }
        let epoch = loadEpoch
        Task { await buildJumpIndex(epoch: epoch, expectedCount: channelCount) }
    }

    private func buildJumpIndex(epoch: Int, expectedCount: Int) async {
        let sourceID = sourceID
        let kind = kind
        let groupTitle = groupTitle
        let letters = await CatalogJumpIndexLoader.load(
            .init(sourceID: sourceID, kind: kind, groupTitle: groupTitle), expectedCount: expectedCount,
            container: modelContext.container, isCurrent: { epoch == loadEpoch },
            sortKey: { cache, offset in
                try await cache.channels(
                    sourceID: sourceID, kind: kind, groupTitle: groupTitle,
                    limit: 1, offset: offset, sort: .nameAsc
                ).first?.sortKey
            }
        )
        guard epoch == loadEpoch, let letters else { return }
        jumpWindow.letters = letters
    }
}

/// **Die Sprungziele der A–Z-Leiste für Film- und Serienraster** (B-972): im Hintergrund gelesen und je Kategorie für
/// die Sitzung gemerkt. Vorher liefen je Öffnen mehrere hundert Einzelabfragen auf dem Bedien-Thread (gemessen rund
/// eine halbe Sekunde bei 5.000 Filmen).
///
/// Sprungziele sind Positionen in **einem** Katalogstand; `CatalogDerivedStore` baut neu, sobald sich die Revision
/// während des Aufbaus ändert, und verwendet nur Stände aus ruhigen Revisionen wieder. Läuft schon ein Schreiber, kann
/// ein einzelner seiner Speichervorgänge unbemerkt bleiben. Was nach dem Anzeigen geschieht, regelt wie
/// bisher das Raster: Ein fertiger Import lädt es samt Leiste neu (`completionCount`).
@MainActor
enum CatalogJumpIndexLoader {
    typealias Letters = [AlphabetJumpIndex.Letter]
    typealias Store = CatalogDerivedStore<Letters>

    private static let store = Store()

    /// - Parameters:
    ///   - expectedCount: die Titelzahl, die das Raster kennt. Nur ein Startwert: Sie kann älter sein als der Katalog.
    ///   - isCurrent: gilt der Lauf des Rasters noch? Vor jeder Sonde gefragt, damit ein überholter nicht zu Ende liest.
    ///   - sortKey: der Sortierschlüssel der Zeile an einer Position, `nil` ohne Zeile; ein Lesefehler wirft.
    /// - Returns: `nil`, wenn der Lauf überholt ist oder sich der Katalog nicht lesen ließ.
    static func load(
        _ key: Store.Key,
        expectedCount: Int,
        container: ModelContainer,
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        sortKey: @escaping @Sendable (ChannelCacheRepository, Int) async throws -> String?
    ) async -> Letters? {
        await store.value(for: key, isWanted: { await isCurrent() }, build: {
            try? await CatalogBackgroundRead.cache(container) { cache in
                // Ist die Kategorie gewachsen, liegt hinter der erwarteten Anzahl noch etwas; geschrumpft liefert die
                // Sonde dort `nil`, und die Suche rechnet es als „hinter dem Ende“.
                var count = max(1, expectedCount)
                while await isCurrent(), try await sortKey(cache, count) != nil { count *= 2 }

                let failed = OSAllocatedUnfairLock(initialState: false)
                let letters = await AlphabetJumpIndex.build(totalCount: count) { offset in
                    guard !failed.withLock({ $0 }) else { return nil }
                    do {
                        guard await isCurrent() else { throw CancellationError() }
                        return try await sortKey(cache, offset)
                    } catch {
                        failed.withLock { $0 = true }
                        return nil
                    }
                }
                guard !failed.withLock({ $0 }) else { throw CancellationError() }
                return letters
            }
        })
    }
}
