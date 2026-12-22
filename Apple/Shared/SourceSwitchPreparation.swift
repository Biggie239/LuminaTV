import CoreGraphics
import Foundation
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

struct PreparedCatalogCategory {
    let groups: [CatalogGroupRow]
    let identity: SourceSwitchPreparedIdentity
    /// B-876: Der Lesepfad hat in dieser Liste Gesperrtes verborgen.
    let hasLockedContent: Bool
    /// B-876: Mit welcher Lese-Epoche die Liste entstand (eine andere liest neu).
    let epoch: ContentLockEpoch
    /// B-908 P6-7c-2a: Die vorbereitete Zahl (Antwort der Gruppenlesung samt Stand und Auftrag). `nil`: Die Zählung ist beim Vorbereiten
    /// gescheitert; es gibt dann keinen vorbereiteten Stand, die Ansicht zählt selbst. Sie gilt erst nach `TitleFavoriteSettle.settle` in der Ansicht.
    var count: PreparedCount?
}

struct PreparedSourceCategories {
    let films: PreparedCatalogCategory
    let series: PreparedCatalogCategory
    let liveGroups: [LiveGroupRow]
    let liveLanguageIndex: LiveGroupLanguageIndex
    let liveFavoriteCount: Int
    let liveIdentity: SourceSwitchPreparedIdentity
    let liveHasLockedContent: Bool
    /// B-876: Mit welcher Lese-Epoche die Listen entstanden (eine andere liest neu).
    let epoch: ContentLockEpoch

    func catalog(for kind: ChannelKind) -> PreparedCatalogCategory? {
        switch kind {
        case .vod: films.count == nil ? nil : films
        case .series: series.count == nil ? nil : series
        case .live: nil
        }
    }
}

struct SourceSwitchArtworkRequest: Hashable, Sendable {
    let url: URL
    let targetSize: CGSize
    let displayScale: CGFloat
    /// Formatfüllend laden (B-823): Beide Achsen der Zielfläche müssen die Gerätepixel erreichen.
    /// Adresse, Zielgröße und dieser Modus sind **ein** Ladeauftrag vom Vorwärmen bis zum Rendern:
    /// Die Karte bestellt dasselbe, sonst reicht der vorgewärmte Eintrag nicht.
    var fillsTarget = false

    var requiredPixelSize: Int {
        max(1, Int((max(targetSize.width, targetSize.height) * displayScale).rounded(.up)))
    }
}

struct SourceSwitchWindowProfile: Equatable {
    let width: CGFloat
    let height: CGFloat
    let displayScale: CGFloat
}

@MainActor
final class SourceSwitchWindowRegistry {
    private var profiles: [UUID: SourceSwitchWindowProfile] = [:]

    func update(id: UUID, width: CGFloat, height: CGFloat, displayScale: CGFloat) -> Bool {
        let profile = SourceSwitchWindowProfile(
            width: max(0, width),
            height: max(0, height),
            displayScale: max(1, displayScale)
        )
        guard profiles[id] != profile else { return false }
        profiles[id] = profile
        return true
    }

    func remove(id: UUID) -> Bool {
        profiles.removeValue(forKey: id) != nil
    }

    func largest(
        fallbackWidth: CGFloat,
        fallbackHeight: CGFloat,
        fallbackScale: CGFloat
    ) -> SourceSwitchWindowProfile {
        SourceSwitchWindowProfile(
            width: max(fallbackWidth, profiles.values.map(\.width).max() ?? 0),
            height: max(fallbackHeight, profiles.values.map(\.height).max() ?? 0),
            displayScale: max(fallbackScale, profiles.values.map(\.displayScale).max() ?? 1)
        )
    }
}

extension SourceSwitchState.Phase {
    var isPreparing: Bool {
        if case .preparing = self { return true }
        return false
    }
}

extension SourceSwitchCoordinator {
    var isPresented: Bool { state.phase != .idle }
    var isPreparing: Bool { state.phase.isPreparing }
    var isFailed: Bool { state.phase == .failed }
    var isRestoringPrevious: Bool { state.phase == .restoringPrevious }
    /// Solange das Fehler-Overlay steht, zählt die Bereitschaft der bisherigen Startseite.
    var isRestorable: Bool { isFailed || isRestoringPrevious }

    var currentStage: SourceSwitchState.Stage? {
        guard case .preparing(let stage) = state.phase else { return nil }
        return stage
    }

    func effectiveSourceID(committedSourceID: UUID?) -> UUID? {
        if suppressesUnpreparedFallback { return nil }
        return isPresented ? state.effectiveSourceID : committedSourceID
    }

    func preparedCategories(for sourceID: UUID?) -> PreparedSourceCategories? {
        guard let sourceID,
              categoryGenerations[sourceID] == DetailCatalogGeneration.shared.current(for: sourceID)
        else { return nil }
        // B-876: Eine Vorbereitung gilt nur für die Lese-Epoche, mit der sie entstand. Eine andere
        // (entsperrt, gesperrt, PIN geändert, Katalog inzwischen importiert) fällt auf den Lesepfad
        // zurück, der sie kennt.
        guard let prepared = categorySnapshots[sourceID], prepared.epoch == lockEpochProvider() else { return nil }
        return prepared
    }

    func largestWindowProfile(
        fallbackWidth: CGFloat,
        fallbackHeight: CGFloat,
        fallbackScale: CGFloat
    ) -> SourceSwitchWindowProfile {
        windowRegistry.largest(
            fallbackWidth: fallbackWidth,
            fallbackHeight: fallbackHeight,
            fallbackScale: fallbackScale
        )
    }
}

/// Verfügbarkeit der beteiligten Quellen und Gültigkeit eines laufenden Wechsels. Liegt hier,
/// weil `SourceSwitchCoordinator.swift` sonst über den Dateilängen-Cap läuft.
extension SourceSwitchCoordinator {
    /// Während ein Wechsel sichtbar ist, hält der Abgleich nur die Verfügbarkeit der beteiligten
    /// Quellen nach — auch CloudKit kann die bisherige Quelle in diesem Fenster löschen. Die
    /// eigentliche Auflösung übernimmt erst der geschlossene Zustand.
    func reconcilePresentedSwitch(sources: [SourceSnapshot]) {
        switch state.presentedReconciliation(availableSourceIDs: sources.map(\.id)) {
        case .trackPrevious(let exists):
            previousSourceExists = exists
        case .failMissingTarget(let previousExists):
            previousSourceExists = previousExists
            fail(String(localized: "Die ausgewählte Quelle ist nicht mehr verfügbar."))
        case .abortRestore:
            previousSourceExists = false
            finishReturn()
        }
    }

    func sourceExists(_ sourceID: UUID, container: ModelContainer) async throws -> Bool {
        try await SourceRepository.make(modelContainer: container).source(id: sourceID) != nil
    }

    func preparationGenerationIsValid(targetID: UUID, operationID: UUID, generation: Int) -> Bool {
        guard operationID == self.operationID,
              sceneReadinessRegistry.isCurrent(generation: generation) else { return false }
        guard SourceSwitchPreparation.catalogGenerationIsCurrent(
            sourceID: targetID, expected: categoryGenerations[targetID]
        ) else {
            restartAfterCatalogChange(operationID: operationID)
            return false
        }
        return true
    }

    func canCommit(targetID: UUID, operationID: UUID, generation: Int) async throws -> Bool {
        guard preparationGenerationIsValid(
            targetID: targetID, operationID: operationID, generation: generation
        ), sceneReadinessRegistry.isReady,
           let container = modelContainer else { return false }
        let targetExists = try await sourceExists(targetID, container: container)
        try Task.checkCancellation()
        guard preparationGenerationIsValid(
            targetID: targetID, operationID: operationID, generation: generation
        ) else { return false }
        guard targetExists else {
            try await failForMissingTarget(container: container, operationID: operationID, generation: generation)
            return false
        }
        return operationID == self.operationID
    }

    /// Letzter Teilnehmer weg: laufende Bildstufe abbrechen. Sonst weitermachen oder warten.
    func syncPreparationToQuorum() {
        guard isPreparing else {
            finishReturnIfReady()
            return
        }
        if sceneReadinessRegistry.shouldAbortInFlightWork {
            invalidateHomeCollectionIfPreparing()
        } else {
            startImagePreparationIfPossible(operationID: operationID)
        }
    }

    func failForMissingTarget(container: ModelContainer, operationID: UUID, generation: Int? = nil) async throws {
        let stillHasPrevious: Bool
        if let previousID = state.previousSourceID {
            stillHasPrevious = try await sourceExists(previousID, container: container)
        } else {
            stillHasPrevious = false
        }
        guard operationID == self.operationID,
              generation.map(sceneReadinessRegistry.isCurrent) ?? true else { return }
        previousSourceExists = stillHasPrevious
        fail(String(localized: "Die ausgewählte Quelle ist nicht mehr verfügbar."))
    }
}

/// Frist der Bildstufe. Liegt hier, damit `SourceSwitchCoordinator.swift` nicht weiter über den
/// Dateilängen-Cap wächst.
extension SourceSwitchCoordinator {
    /// Notausgang offline: Die Bildstufe ist die einzige Wartestelle, die an einer fremden
    /// Gegenstelle hängt. Ohne erreichbares Netz kämen die Poster nie und das Vollbild bliebe
    /// stehen. Gilt pro Lauf der Bildstufe — ein Neustart bekommt eine frische Frist.
    ///
    /// Die Frist hält auch dann, wenn die Vorwärmung noch läuft: `DeadlineRace.start` kehrt hart
    /// nach der Frist zurück, die restliche Arbeit läuft unter `imagePrefetchTask` weiter und
    /// füllt nur den Bildspeicher.
    nonisolated static let imageStageDeadline = Duration.seconds(5)

    /// Startet die Vorwärmung der sichtbaren Poster und wartet höchstens `imageStageDeadline`
    /// darauf. Der zurückgegebene Besitz landet in `imagePrefetchTask`; ein noch laufender
    /// Nachlauf des vorigen Anlaufs wird vorher abgeräumt.
    func awaitVisibleImages(_ requests: [SourceSwitchArtworkRequest]) async {
        imagePrefetchTask?.cancel()
        imagePrefetchTask = await DeadlineRace.start(
            { await SourceSwitchPreparation.images(requests) },
            waitingAtMost: Self.imageStageDeadline
        )
    }
}

enum SourceSwitchPreparation {
    private struct NormalizationKey: Hashable {
        let url: URL
        let fillsTarget: Bool
    }

    static func normalizedImages(
        _ requests: Set<SourceSwitchArtworkRequest>
    ) -> [SourceSwitchArtworkRequest] {
        // Je Adresse UND Modus: Eine gefüllte und eine eingepasste Fassung derselben Adresse sind
        // verschiedene Aufträge.
        Dictionary(grouping: requests, by: { NormalizationKey(url: $0.url, fillsTarget: $0.fillsTarget) })
            .compactMap { _, variants in
            variants.max { $0.requiredPixelSize < $1.requiredPixelSize }
        }
    }

    @MainActor
    static func catalogGenerationIsCurrent(sourceID: UUID, expected: Int?) -> Bool {
        expected == DetailCatalogGeneration.shared.current(for: sourceID)
    }

    nonisolated static func categories(
        sourceID: UUID,
        container: ModelContainer,
        epoch: ContentLockEpoch,
        star: TitleStarMode
    ) async throws -> PreparedSourceCategories {
        let locks = epoch.scope
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: container)
        // Der Datenstand der Zählung wird **vor** den Lesungen erfasst: Eine Serien-Reparatur oder ein Katalog-Commit währenddessen macht die
        // vorbereitete Zahl ungültig, statt von der Vorbereitung mit dem neuen Stand versehen zu werden.
        let start = await MainActor.run {
            CountStart(
                healRevision: UserDefaults.standard.integer(forKey: SeriesDirectoryHealCoordinator.revisionKey),
                catalogGeneration: DetailCatalogGeneration.shared.current(for: sourceID),
                healStand: TitleKeyRehealStand.shared.stand(for: sourceID)
            )
        }
        let films = try await catalog(kind: .vod, sourceID: sourceID, cache: cache, container: container, epoch: epoch, star: star, start: start)
        let series = try await catalog(
            kind: .series, sourceID: sourceID, cache: cache, container: container, epoch: epoch, star: star, start: start
        )
        let liveListing = try await cache.groupListing(sourceIDs: [sourceID], kind: .live, locks: locks)
        let live = liveListing.summaries
        let liveFavorite = try await favoriteInput(kind: .live, sourceID: sourceID, cache: cache, locks: locks)
        let liveHiddenIDs = try await cache.hiddenGroupRecordIDs(kind: .live, sourceIDs: [sourceID])
        let liveFavoriteGroupIDs = try await cache.favoriteGroupRecordIDs(kind: .live, sourceIDs: [sourceID])
        // B-834: Favoriten-Kategorien zuerst, wie im Lader des Live-Tabs.
        let liveRows = ChannelCacheRepository.favoritesFirst(live).map {
            LiveGroupRow(summary: $0)
        }
        return await MainActor.run {
            PreparedSourceCategories(
                films: films.prepared(),
                series: series.prepared(),
                liveGroups: liveRows,
                liveLanguageIndex: LiveGroupLanguageIndex.make(for: liveRows),
                liveFavoriteCount: liveFavorite.count,
                liveIdentity: SourceSwitchPreparedIdentity(
                    favoriteIDs: liveFavorite.ids, hiddenGroupIDs: liveHiddenIDs,
                    favoriteGroupIDs: liveFavoriteGroupIDs
                ),
                liveHasLockedContent: liveListing.hasLockedContent,
                epoch: epoch
            )
        }
    }

    /// Der fachliche Datenstand vor den Lesungen (Serien-Reparaturrevision, Katalog-Generation der Quelle).
    private struct CountStart {
        let healRevision: Int
        let catalogGeneration: Int
        let healStand: Int
    }

    private struct CatalogDraft {
        let kind: ChannelKind
        let start: CountStart
        let readMode: TitleListMode
        let hasLockedContent: Bool
        let epoch: ContentLockEpoch
        let groups: [CatalogGroupRow]
        let countReading: TitleFavoriteGroupReading?
        let countKey: CatalogCountKey
        let sourceID: UUID
        let favoriteSignatures: [FavoriteRowSignature]
        let favoriteIDs: [UUID]
        let hiddenGroupIDs: [UUID]
        let favoriteGroupIDs: [UUID]

        func prepared() -> PreparedCatalogCategory {
            let seriesHealRevision = kind == .series ? start.healRevision : 0
            return PreparedCatalogCategory(
                groups: groups,
                identity: SourceSwitchPreparedIdentity(
                    favoriteIDs: favoriteIDs,
                    hiddenGroupIDs: hiddenGroupIDs,
                    favoriteGroupIDs: favoriteGroupIDs,
                    seriesHealRevision: seriesHealRevision
                ),
                hasLockedContent: hasLockedContent,
                epoch: epoch,
                count: countReading.map {
                    PreparedCount(
                        reading: $0, key: countKey,
                        scope: CatalogCountScope(
                            sourceIDs: [sourceID], importPresented: false, favorites: favoriteSignatures,
                            hiddenGroupIDs: Set(hiddenGroupIDs), favoriteGroupIDs: Set(favoriteGroupIDs),
                            healRevision: seriesHealRevision, hiddenTick: 0
                        ),
                        readMode: readMode, catalogGeneration: start.catalogGeneration,
                        healStand: start.healStand
                    )
                }
            )
        }
    }

    private struct FavoriteInput {
        let ids: [UUID]
        let count: Int
    }

    /// Die Abdrücke der Favoritenzeilen (Quelle, Art) **vor** der Zahl gelesen: Ändert sich eine Zeile dazwischen, weicht der Auftrag ab.
    nonisolated private static func favoriteSignatures(kind: ChannelKind, sourceID: UUID, container: ModelContainer) -> [FavoriteRowSignature] {
        let kindRaw = kind.rawValue
        let context = ModelContext(container)
        let rows = (try? context.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.kindRawValue == kindRaw && $0.sourceID == sourceID }
        ))) ?? []
        return FavoriteRowSignature.signatures(of: rows)
    }

    // Die Eingaben einer Art sind der Auftrag der Vorbereitung; ein Bündel würde sie nur verstecken.
    // swiftlint:disable:next function_parameter_count
    nonisolated private static func catalog(
        kind: ChannelKind, sourceID: UUID, cache: ChannelCacheRepository, container: ModelContainer, epoch: ContentLockEpoch,
        star: TitleStarMode, start: CountStart
    ) async throws -> CatalogDraft {
        let locks = epoch.scope
        let listing = try await cache.groupListing(sourceIDs: [sourceID], kind: kind, locks: locks)
        let groups = listing.summaries
        // Nur die Kennungen: Die Zahl kommt aus der Gruppenlesung, die Basisleser laufen kein zweites Mal.
        let favoriteIDs = try await cache.favoriteChannelRecordIDs(kind: kind, sourceIDs: [sourceID])
        let hiddenGroupIDs = try await cache.hiddenGroupRecordIDs(kind: kind, sourceIDs: [sourceID])
        let favoriteGroupIDs = try await cache.favoriteGroupRecordIDs(kind: kind, sourceIDs: [sourceID])
        let signatures = favoriteSignatures(kind: kind, sourceID: sourceID, container: container)
        let reading = try await PreparedCount.read(kind: kind, sourceID: sourceID, cache: cache, locks: locks, star: star)
        return CatalogDraft(
            kind: kind, start: start, readMode: star.mode,
            hasLockedContent: listing.hasLockedContent,
            epoch: epoch,
            groups: ChannelCacheRepository.favoritesFirst(groups).map {
                CatalogGroupRow(summary: $0)
            },
            countReading: reading,
            countKey: CatalogCountKey(sourceID: sourceID, kind: kind, star: star.bundles ? star : nil),
            sourceID: sourceID,
            favoriteSignatures: signatures,
            favoriteIDs: favoriteIDs,
            hiddenGroupIDs: hiddenGroupIDs,
            favoriteGroupIDs: favoriteGroupIDs
        )
    }

    #if DEBUG
    /// Prüfnaht (nur Debug, nur Tests): lässt die Zählung der Vorbereitung scheitern oder abbrechen.
    @TaskLocal static var countFault: (@Sendable () throws -> Void)?
    #endif

    nonisolated private static func favoriteInput(
        kind: ChannelKind, sourceID: UUID, cache: ChannelCacheRepository, locks: ContentLockScope
    ) async throws -> FavoriteInput {
        let ids = try await cache.favoriteChannelRecordIDs(kind: kind, sourceIDs: [sourceID])
        let count = try await cache.favoriteChannelSnapshots(
            kind: kind, sourceIDs: [sourceID], locks: locks.snapshot
        ).count
        return FavoriteInput(ids: ids, count: count)
    }

    nonisolated static func images(_ requests: [SourceSwitchArtworkRequest]) async {
        await withTaskGroup(of: Void.self) { group in
            var iterator = requests.makeIterator()
            for _ in 0..<6 {
                guard let request = iterator.next() else { break }
                group.addTask { await prefetch(request) }
            }
            for await _ in group {
                guard let request = iterator.next() else { continue }
                group.addTask { await prefetch(request) }
            }
        }
    }

    nonisolated private static func prefetch(_ request: SourceSwitchArtworkRequest) async {
        _ = await PosterImagePreheater.shared.prefetch(
            url: request.url,
            targetSize: request.targetSize,
            displayScale: request.displayScale,
            fillsTarget: request.fillsTarget
        )
    }
}
