import Testing
@testable import IPTVSync

@Suite("Archiv-Freigabe (B-891)")
struct ArchivePlaybackReleaseGateTests {
    @Test("Dieser Build bietet die Archiv-Wiedergabe an (PR 6)")
    func offered() {
        #expect(ArchivePlaybackReleaseGate.isOfferedInThisBuild)
    }
}
