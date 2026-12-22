import Observation
import IPTVSync
import IPTVDownloads

@MainActor
@Observable
final class DownloadMigrationPresentation {
    var phase: DownloadMigrationPresentationPhase = .running
}
