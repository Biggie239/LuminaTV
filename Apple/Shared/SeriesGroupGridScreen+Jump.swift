import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Sprungmechanik des Serien-Verzeichnisses — Zwilling von `CatalogGroupGridScreen+Jump.swift`,
/// Begründung der Verschiebung steht dort (B-745).
///
/// **Der eine inhaltliche Unterschied:** Das Serien-Verzeichnis filtert nicht nach
/// `ChannelTitleFilter`, es gibt hier also keine Parallelliste echter Katalog-Offsets. Die
/// Ankerzeile ist deshalb direkt der Abstand zum Fensterstart.
extension SeriesGroupGridScreen {
    /// Zwilling von `CatalogGroupGridScreen.jump(to:)` — Begründung des Fensters vor dem Ziel
    /// steht dort und in `JumpWindowPlan`.
    ///
    /// **Ein Unterschied zum Filme-Raster:** Das Serien-Verzeichnis filtert nicht nach
    /// `ChannelTitleFilter` (s. `fetchPreviousPage` unten), es gibt hier also keine
    /// `absoluteOffsets`-Parallelliste. Die Ankerzeile ist deshalb direkt der Abstand zum
    /// Fensterstart — keine Lücken, die ihn verschieben könnten.
    func jump(to letter: AlphabetJumpIndex.Letter) {
        loadEpoch += 1
        let epoch = loadEpoch
        isLoadingInitial = true
        isLoadingMore = false
        seriesRows = []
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
            if windowStart < letter.offset, !reachedEnd {
                await fetchPage(epoch: epoch)
                guard epoch == loadEpoch else { return }
            }
            isLoadingInitial = false
            // Kein `withAnimation`: harter Sprung, zugleich das richtige Verhalten bei
            // „Bewegung reduzieren".
            jumpAnchorID = jumpAnchorRowID(target: letter.offset, windowStart: windowStart)
        }
    }

    /// `ForEach`-Identität der Ankerzeile — muss exakt `IndexedSeriesRow.id` treffen
    /// (`"<absoluterOffset>|<series.id>"`), sonst bliebe der Sprung wirkungslos.
    private func jumpAnchorRowID(target: Int, windowStart: Int) -> String? {
        let index = target - windowStart
        guard seriesRows.indices.contains(index) else { return nil }
        return "\(target)|\(seriesRows[index].id)"
    }

    func loadPrevious() async {
        guard !jumpWindow.isLoadingPrevious, jumpWindow.baseOffset > 0 else { return }
        let epoch = loadEpoch
        jumpWindow.isLoadingPrevious = true
        await fetchPreviousPage(epoch: epoch)
        guard epoch == loadEpoch else { return }
        jumpWindow.isLoadingPrevious = false
    }

    /// Gespiegeltes `fetchPage`: EIN Fetch der Seite VOR `baseOffset`, davor gestellt (kein
    /// Promo-Skip-Loop nötig — das Serien-Verzeichnis filtert anders als der Kanal-Feed nicht
    /// nach `ChannelTitleFilter`, s. `fetchPage`-Pendant oben).
    private func fetchPreviousPage(epoch: Int) async {
        let container = modelContext.container
        let sourceID = sourceID
        let groupTitle = groupTitle
        let sort = sort
        let pageStart = max(0, jumpWindow.baseOffset - pageSize)
        let requestedCount = jumpWindow.baseOffset - pageStart
        let result = try? await CatalogBackgroundRead.cache(container) {
            try await $0.series(
                sourceID: sourceID, groupTitle: groupTitle,
                limit: requestedCount, offset: pageStart, sort: sort
            )
        }
        guard epoch == loadEpoch else { return }
        // B-633: Ein fehlgeschlagener Read ist kein Gruppenanfang. Den Sprunganker nur nach
        // einer tatsächlich leeren Seite zurücksetzen, damit ein späterer Fokuswechsel erneut
        // laden kann.
        guard let page = result else { return }
        guard !page.isEmpty else {
            jumpWindow.baseOffset = 0
            return
        }
        await cardFaces.hold(page, store: artworkLoaderProvider.sharedArtworkStore) { epoch == loadEpoch }
        guard epoch == loadEpoch else { return }
        seriesRows.insert(contentsOf: page, at: 0)
        jumpWindow.baseOffset = pageStart
    }

    func syncJumpStateAfterLoad() {
        let key = "\(sortRaw)|\(loadedCompletionCount)"
        guard key != jumpWindow.lastBuildKey else { return }
        jumpWindow.lastBuildKey = key
        jumpWindow.baseOffset = 0
        jumpVisibilityTracker.visibleAbsoluteOffsets = []
        jumpWindow.letters = []
        // B-724: Sprunganker gehört zum verworfenen Fenster — Begründung im Filme-Zwilling.
        jumpAnchorID = nil
        guard sort == .nameAsc, let channelCount, channelCount > 0 else { return }
        let epoch = loadEpoch
        Task { await buildJumpIndex(epoch: epoch, expectedCount: channelCount) }
    }

    private func buildJumpIndex(epoch: Int, expectedCount: Int) async {
        let sourceID = sourceID
        let groupTitle = groupTitle
        let letters = await CatalogJumpIndexLoader.load(
            .init(sourceID: sourceID, kind: .series, groupTitle: groupTitle), expectedCount: expectedCount,
            container: modelContext.container, isCurrent: { epoch == loadEpoch },
            sortKey: { cache, offset in
                try await cache.series(
                    sourceID: sourceID, groupTitle: groupTitle, limit: 1, offset: offset, sort: .nameAsc
                ).first?.sortKey
            }
        )
        guard epoch == loadEpoch, let letters else { return }
        jumpWindow.letters = letters
    }
}
