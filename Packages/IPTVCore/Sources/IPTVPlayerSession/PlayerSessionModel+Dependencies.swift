import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync
import IPTVDownloads

extension PlayerSessionModel {
    public struct Dependencies {
        public let engineFactory: any PlaybackEngineFactory
        public let pipHolder: any PiPHandoffHolding
        public let downloadFileLeasing: any PlaybackFileLeasing
        public let sourceHolding: any PlaybackSourceHolding
        public let modelContainer: ModelContainer
        public let onDismissRequested: () -> Void
        public let onZapAnnouncement: (String) -> Void
        /// Sperrstand für das Zappen (B-876): Der Zapp-Kern überspringt einzeln gesperrte Sender.
        /// `nil` (Vorgabe) heißt: nichts wird übersprungen — das Verhalten ohne Jugendschutz.
        public var contentLock: ContentLockSnapshotBox?
        /// „Laufende Sendung von vorn" (B-891): Freigabe, Uhr und Archiv-Adresse, siehe
        /// `PlayerSessionModel.ArchiveAccess`. Ab Werk der Produktionsweg hinter dem Gate.
        public var archive: ArchiveAccess = .live
        /// Abschnittsmarken (B-907). `nil` (Vorgabe): keine Funktion, Verhalten wie ohne B-907.
        public var episodeSegments: EpisodeSegmentsAccess?
        /// Titelstand beim Erststart eines Films (B-908 P4b). `nil` (Vorgabe): Verhalten wie ohne die Funktion.
        public var titleResume: TitleResumeAccess?
        /// Titelweiter Folgenstand beim Erststart einer Serienfolge (B-908 P5e). `nil` (Vorgabe): Basisweg.
        public var titleEpisodeResume: TitleEpisodeResumeAccess?

        public init(
            engineFactory: any PlaybackEngineFactory,
            pipHolder: any PiPHandoffHolding,
            downloadFileLeasing: any PlaybackFileLeasing,
            sourceHolding: any PlaybackSourceHolding,
            modelContainer: ModelContainer,
            onDismissRequested: @escaping () -> Void,
            onZapAnnouncement: @escaping (String) -> Void = { _ in }
        ) {
            self.engineFactory = engineFactory
            self.pipHolder = pipHolder
            self.downloadFileLeasing = downloadFileLeasing
            self.sourceHolding = sourceHolding
            self.modelContainer = modelContainer
            self.onDismissRequested = onDismissRequested
            self.onZapAnnouncement = onZapAnnouncement
            self.sleep = { duration in try await Task.sleep(for: duration) }
            self.resolvePlaybackURL = { item, source in
                try await PlayerSessionModel.sharedResolver.resolveStream(
                    item: item, source: source, allowsCellular: true
                )
            }
            self.refusalProbe = { url in
                await PlaybackRefusalProbe().verdict(for: url)
            }
        }

        /// Interner Test-Einstieg: Produktionsaufrufer verwenden weiterhin den öffentlichen Initializer.
        init(
            engineFactory: any PlaybackEngineFactory,
            pipHolder: any PiPHandoffHolding,
            downloadFileLeasing: any PlaybackFileLeasing,
            sourceHolding: any PlaybackSourceHolding,
            modelContainer: ModelContainer,
            onDismissRequested: @escaping () -> Void,
            onZapAnnouncement: @escaping (String) -> Void = { _ in },
            sleep: @escaping @Sendable (Duration) async throws -> Void,
            resolvePlaybackURL: @escaping @Sendable (PlayableItem, SourceSnapshot) async throws -> ResolvedStream,
            refusalProbe: @escaping @Sendable (URL) async -> PlaybackRefusalCheck.Verdict?,
            archive: ArchiveAccess = .live
        ) {
            self.engineFactory = engineFactory
            self.pipHolder = pipHolder
            self.downloadFileLeasing = downloadFileLeasing
            self.sourceHolding = sourceHolding
            self.modelContainer = modelContainer
            self.onDismissRequested = onDismissRequested
            self.onZapAnnouncement = onZapAnnouncement
            self.sleep = sleep
            self.resolvePlaybackURL = resolvePlaybackURL
            self.refusalProbe = refusalProbe
            self.archive = archive
        }

        let sleep: @Sendable (Duration) async throws -> Void
        let resolvePlaybackURL: @Sendable (PlayableItem, SourceSnapshot) async throws -> ResolvedStream
        let refusalProbe: @Sendable (URL) async -> PlaybackRefusalCheck.Verdict?
    }

    /// Wird im View-Task vor dem ersten Ladeversuch angehängt.
    var attachedDependencies: Dependencies {
        guard let dependencies else {
            preconditionFailure("PlayerSessionModel muss vor der Nutzung Abhängigkeiten erhalten.")
        }
        return dependencies
    }

    var engineFactory: any PlaybackEngineFactory { attachedDependencies.engineFactory }
    var pipHolder: any PiPHandoffHolding { attachedDependencies.pipHolder }
    var downloadFileLeasing: any PlaybackFileLeasing { attachedDependencies.downloadFileLeasing }
    var sourceHolding: any PlaybackSourceHolding { attachedDependencies.sourceHolding }
    var modelContainer: ModelContainer { attachedDependencies.modelContainer }
}
