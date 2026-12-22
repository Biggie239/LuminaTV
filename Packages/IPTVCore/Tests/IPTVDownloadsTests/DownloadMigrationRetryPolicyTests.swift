import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadMigrationRetryPolicyTests {
    @Test("Jeder Fehler behält genau den Vorgang, der erneut versucht werden muss")
    func failureRetainsItsRetryOperation() {
        #expect(
            DownloadMigrationPresentationPhase.failed(.migration).retryOperation == .migration
        )
        #expect(
            DownloadMigrationPresentationPhase.failed(.noticeAcknowledgement).retryOperation
                == .noticeAcknowledgement
        )
        #expect(DownloadMigrationPresentationPhase.running.retryOperation == nil)
    }
}
