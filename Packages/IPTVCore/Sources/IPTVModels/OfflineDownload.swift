import Foundation
import SwiftData

/// Die rein lokale, sichtbare Identität eines Offline-Downloads (B-699).
/// Zustands- und Dateiwahrheit liegen ausschließlich an seinen Versuchen.
@Model
public final class OfflineDownload {
    public var id: UUID = UUID()
    public var streamID: String = ""
    public var sourceID: UUID?
    public var kindRawValue: String = ChannelKind.vod.rawValue
    public var displayTitle: String = ""
    public var episodeSeriesTitle: String?
    public var containerExtension: String?
    public var normalizedStreamKey: String?
    public var providerArtworkURL: String?
    /// Gruppentitel (Kategorie) des Katalogeintrags zum Zeitpunkt des Einreihens (B-876 PR 8): Damit
    /// folgt ein Download der Sperre seiner Kategorie, auch wenn die Katalogzeile später fehlt.
    /// Additiv und optional (leichte Migration); rein lokal wie die ganze Tabelle, nie CloudKit.
    /// `nil` bei Bestandszeilen und bei Quellen ohne Gruppe.
    public var groupTitle: String?
    /// Kennung der Elternserie einer Xtream-Folge beim Einreihen (B-876 PR 8): Die Sperr-Prüfung
    /// urteilt mit der **heutigen** Kategorie dieser Serie, nie nur mit dem gespeicherten Gruppentitel.
    /// Additiv, optional, rein lokal; `nil` bei Bestandszeilen, Filmen und M3U-Folgen.
    public var parentSeriesStreamID: String?
    public var createdAt: Date = Date()
    public var allowsCellular: Bool = false
    public var currentAttemptID: UUID?

    @Relationship(deleteRule: .cascade, inverse: \DownloadAttempt.download)
    public var attempts: [DownloadAttempt] = []

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .vod }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        streamID: String,
        sourceID: UUID,
        kind: ChannelKind,
        displayTitle: String,
        episodeSeriesTitle: String? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        allowsCellular: Bool = false,
        providerArtworkURL: String? = nil,
        groupTitle: String? = nil,
        parentSeriesStreamID: String? = nil
    ) {
        self.streamID = streamID
        self.sourceID = sourceID
        kindRawValue = kind.rawValue
        self.displayTitle = displayTitle
        self.episodeSeriesTitle = episodeSeriesTitle
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.allowsCellular = allowsCellular
        self.providerArtworkURL = providerArtworkURL
        self.groupTitle = groupTitle
        self.parentSeriesStreamID = parentSeriesStreamID
    }
}
