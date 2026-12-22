import Foundation
import IPTVModels

enum DownloadAttemptRole: Sendable, Equatable {
    case current
    case retained
}

struct DownloadAttemptMatch: Sendable, Equatable {
    let snapshot: DownloadSnapshot
    let role: DownloadAttemptRole
    let resumeStatus: DownloadStatus?
    let cellularSynthesized: Bool
    let cellularStalled: Bool
    let awaitsTerminalEvent: Bool
}
