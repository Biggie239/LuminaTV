import Foundation
import SwiftData

/// Persistierter Zustand eines einzelnen Systemversuchs. Interne Zustände werden beim Erzeugen
/// eines `DownloadSnapshot` auf den unveränderten sichtbaren `DownloadStatus` projiziert.
public enum DownloadAttemptStatus: String, Codable, Sendable, CaseIterable {
    case queued
    case preparing
    case downloading
    case interrupted
    case awaitingEvidence
    case preempting
    case suspended
    case cancelling
    case discarding
    case removing
    case finishing
    case completed
    case failed
    case cancelled
}

@Model
public final class DownloadAttempt {
    #Index<DownloadAttempt>([\.downloadID], [\.attemptID])

    public var id: UUID = UUID()
    public var downloadID: UUID = UUID()
    public var attemptID: UUID = UUID()
    /// Eine wartende Zeile vor dem ersten Claim besitzt bereits einen Versuch, aber noch keine
    /// Systemkennung. Beim Claim wird ausschließlich diese Platzhalterkennung ersetzt.
    public var isPlaceholder: Bool = false
    public var statusRawValue: String = DownloadAttemptStatus.queued.rawValue
    public var failureReasonRawValue: String?
    /// Warum der Versuch in `suspended` wartet (B-859). Additiv mit Vorgabewert im **lokalen**
    /// Store; `nil` heißt in `suspended`: von der Nutzerin freigegeben, wartet auf den Claim.
    public var suspensionReasonRawValue: String?
    public var byteCount: Int64 = 0
    public var expectedByteCount: Int64?
    public var relativeFilePath: String?
    public var cellularSynthesized: Bool = false
    public var cellularStalled: Bool = false
    /// Exakte Versuchszeile, die ein verspäteter Dateikandidat beim Aufstieg verdrängt hat.
    /// Der Zustand bleibt ausschließlich an jener Zeile; diese Kennung ist nur die kurzlebige
    /// Rücksprungkante für eine fehlgeschlagene Dateiprüfung oder Endablage.
    public var storageFallbackAttemptID: UUID?
    public var discardingFromStatusRawValue: String?
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var download: OfflineDownload?

    public var status: DownloadAttemptStatus {
        get { DownloadAttemptStatus(rawValue: statusRawValue) ?? .failed }
        set { statusRawValue = newValue.rawValue }
    }

    public var failureReason: DownloadFailureReason? {
        get { failureReasonRawValue.flatMap(DownloadFailureReason.init(rawValue:)) }
        set { failureReasonRawValue = newValue?.rawValue }
    }

    public var suspensionReason: DownloadSuspensionReason? {
        get { suspensionReasonRawValue.flatMap(DownloadSuspensionReason.init(rawValue:)) }
        set { suspensionReasonRawValue = newValue?.rawValue }
    }

    public init(
        downloadID: UUID,
        attemptID: UUID = UUID(),
        status: DownloadAttemptStatus,
        failureReason: DownloadFailureReason? = nil,
        isPlaceholder: Bool = false
    ) {
        self.downloadID = downloadID
        self.attemptID = attemptID
        statusRawValue = status.rawValue
        failureReasonRawValue = failureReason?.rawValue
        self.isPlaceholder = isPlaceholder
    }
}
