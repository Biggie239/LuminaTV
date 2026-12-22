import Foundation
import SwiftData
import IPTVModels
import IPTVSync
@testable import IPTVPlayerSession

// Freie Bausteine des Prüfaufbaus, aus `PlayerSessionTestSupport.swift` herausgelöst
// (Dateilängen-Gate, B-891) — unverändert.

func makeSessionContainer() throws -> ModelContainer {
    try ModelContainerFactory.makeInMemoryContainer()
}

func makeSessionSource(id: UUID = UUID(), kind: SourceKind = .m3uURL) -> SourceSnapshot {
    SourceSnapshot(
        id: id,
        kind: kind,
        displayName: "Testquelle",
        credentialRef: nil,
        createdAt: Date(timeIntervalSince1970: 1)
    )
}

func seedSessionSource(_ source: SourceSnapshot, in container: ModelContainer) throws {
    let context = ModelContext(container)
    let row = Source(kind: source.kind, displayName: source.displayName, credentialRef: source.credentialRef)
    row.id = source.id
    context.insert(row)
    try context.save()
}

func seedSessionProgress(
    streamID: String,
    sourceID: UUID,
    kind: ChannelKind = .vod,
    position: Double = 42,
    duration: Double = 100,
    finished: Bool = false,
    in container: ModelContainer
) throws {
    let context = ModelContext(container)
    context.insert(WatchProgress(
        streamID: streamID,
        sourceID: sourceID,
        kind: kind,
        positionSeconds: position,
        durationSeconds: duration,
        finished: finished
    ))
    try context.save()
}

func sessionItem(
    streamID: String = UUID().uuidString,
    title: String = "Testtitel",
    kind: ChannelKind = .vod,
    sourceID: UUID? = nil,
    localDownloadID: UUID? = nil,
    containerExtension: String? = "mp4",
    streamURL: String? = nil,
    episodeNumbering: EpisodeNumbering? = nil,
    seriesTitle: String? = nil,
    parentSeriesStreamID: String? = nil,
    titleKey: String? = nil
) -> PlayableItem {
    PlayableItem(
        streamID: streamID,
        title: title,
        kind: kind,
        containerExtension: containerExtension,
        streamURL: streamURL,
        sourceID: sourceID,
        seriesTitle: seriesTitle,
        localDownloadID: localDownloadID,
        parentSeriesStreamID: parentSeriesStreamID,
        episodeNumbering: episodeNumbering,
        titleKey: titleKey
    )
}

func sessionMedia(
    id: String = "media",
    url: URL = URL(string: "https://example.invalid/video.mp4")!,
    kind: MediaKind = .onDemand,
    streamType: StreamType = .nativeFile
) -> MediaItem {
    MediaItem(id: id, title: id, url: url, streamType: streamType, kind: kind)
}

func isFailed(_ phase: PlayerSessionModel.Phase) -> Bool {
    if case .failed = phase { return true }
    return false
}

func failureIsProviderRefusal(_ phase: PlayerSessionModel.Phase) -> Bool {
    if case .failed(.providerRefusesTitle) = phase { return true }
    return false
}
