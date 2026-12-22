import Foundation
import SwiftData

public enum DownloadStorageMigrationPhase: String, Codable, Sendable, CaseIterable {
    case notStarted
    case artifactsPending
    case complete
}

/// Wiederaufnehmbarer, rein lokaler Fortschritt des einmaligen B-699-Resets.
@Model
public final class DownloadStorageMigrationState {
    public var id: UUID = UUID()
    public var version: Int = 0
    public var phaseRawValue: String = DownloadStorageMigrationPhase.notStarted.rawValue
    public var hadLegacyDownloads: Bool = false
    public var noticePending: Bool = false

    public var phase: DownloadStorageMigrationPhase {
        get { DownloadStorageMigrationPhase(rawValue: phaseRawValue) ?? .notStarted }
        set { phaseRawValue = newValue.rawValue }
    }

    public init(
        version: Int,
        phase: DownloadStorageMigrationPhase = .notStarted,
        hadLegacyDownloads: Bool = false,
        noticePending: Bool = false
    ) {
        self.version = version
        phaseRawValue = phase.rawValue
        self.hadLegacyDownloads = hadLegacyDownloads
        self.noticePending = noticePending
    }
}
