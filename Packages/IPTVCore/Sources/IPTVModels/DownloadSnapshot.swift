import Foundation

/// Sendbare Projektion eines sichtbaren Downloads. Modellobjekte verlassen ihren Kontext nie.
///
/// **Der einzige Download-Typ, den der Kern kennt (B-771).** Hier liegen nur die gespeicherten
/// Felder und der memberwise-Initializer. Die Ableitung aus `OfflineDownload` und die Fragen
/// nach erlaubten Artefakten brauchen die Download-Zustandsmaschine und stehen als Extension
/// beim Download-Subsystem (`DownloadSnapshot+Registry.swift`). Der Kern liest den Snapshot nur —
/// `PlayableItem` und `EpisodeAutoplayQueue` greifen ausschließlich auf die Felder zu.
public struct DownloadSnapshot: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let streamID: String
    public let sourceID: UUID?
    public let kind: ChannelKind
    public let displayTitle: String
    public let episodeSeriesTitle: String?
    public let containerExtension: String?
    public let normalizedStreamKey: String?
    public let currentAttemptID: UUID?
    public let retainedAttemptIDs: Set<UUID>
    public let relativeFilePath: String?
    public let byteCount: Int64
    public let expectedByteCount: Int64?
    public let allowsCellular: Bool
    public let cellularStalled: Bool
    public let cellularSynthesized: Bool
    public let status: DownloadStatus
    public let failureReason: DownloadFailureReason?
    /// Nur in `suspended` (und `preempting` auf dem Weg dorthin) belegt; in `suspended` heißt
    /// `nil`: freigegeben, wartet auf den Claim (B-859).
    public let suspensionReason: DownloadSuspensionReason?
    public let createdAt: Date
    public let providerArtworkURL: String?
    /// B-876 PR 8: Gruppentitel des Katalogeintrags beim Einreihen; `nil` bei Bestandszeilen.
    public let groupTitle: String?
    /// Kennung der Elternserie einer Xtream-Folge (siehe `OfflineDownload.parentSeriesStreamID`).
    public let parentSeriesStreamID: String?

    public init(
        id: UUID,
        streamID: String,
        sourceID: UUID?,
        kind: ChannelKind,
        displayTitle: String,
        episodeSeriesTitle: String?,
        containerExtension: String?,
        normalizedStreamKey: String?,
        currentAttemptID: UUID?,
        retainedAttemptIDs: Set<UUID>,
        relativeFilePath: String?,
        byteCount: Int64,
        expectedByteCount: Int64?,
        allowsCellular: Bool,
        cellularStalled: Bool,
        cellularSynthesized: Bool,
        status: DownloadStatus,
        failureReason: DownloadFailureReason?,
        suspensionReason: DownloadSuspensionReason? = nil,
        createdAt: Date,
        providerArtworkURL: String?,
        groupTitle: String? = nil,
        parentSeriesStreamID: String? = nil
    ) {
        self.id = id
        self.streamID = streamID
        self.sourceID = sourceID
        self.kind = kind
        self.displayTitle = displayTitle
        self.episodeSeriesTitle = episodeSeriesTitle
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.currentAttemptID = currentAttemptID
        self.retainedAttemptIDs = retainedAttemptIDs
        self.relativeFilePath = relativeFilePath
        self.byteCount = byteCount
        self.expectedByteCount = expectedByteCount
        self.allowsCellular = allowsCellular
        self.cellularStalled = cellularStalled
        self.cellularSynthesized = cellularSynthesized
        self.status = status
        self.failureReason = failureReason
        self.suspensionReason = suspensionReason
        self.createdAt = createdAt
        self.providerArtworkURL = providerArtworkURL
        self.groupTitle = groupTitle
        self.parentSeriesStreamID = parentSeriesStreamID
    }
}
