import Foundation
import Testing
@testable import IPTVSync

@Suite("AppReadyMarker — Marke „App bereit“ (B-874)")
struct AppReadyMarkerTests {
    @Test func firesExactlyOncePerInstance() {
        let marker = AppReadyMarker()
        #expect(marker.markReady(.emptyState, processStart: nil))
        #expect(!marker.markReady(.content, processStart: nil))
        #expect(!marker.markReady(.emptyState, processStart: nil))
    }

    @Test func elapsedMillisecondsRoundsDown() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(AppReadyMarker.elapsedMilliseconds(from: start, to: start.addingTimeInterval(1.2349)) == 1_234)
        #expect(AppReadyMarker.elapsedMilliseconds(from: start, to: start) == 0)
    }

    @Test func unknownOrFutureStartGivesNoNumber() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(AppReadyMarker.elapsedMilliseconds(from: nil, to: now) == nil)
        #expect(AppReadyMarker.elapsedMilliseconds(from: now.addingTimeInterval(5), to: now) == nil)
    }

    @Test func processStartLiesInThePast() throws {
        let start = try #require(ProcessStartTime.current())
        let now = Date()
        #expect(start <= now)
        // Der Testprozess läuft nicht seit Tagen.
        #expect(now.timeIntervalSince(start) < 24 * 60 * 60)
    }

    // MARK: - Wann gemeldet wird

    private func inputs(
        interactive: Bool = true, overlay: Bool = false, sources: Bool = true,
        built: Bool = true, awaitingSeed: Bool = false
    ) -> AppReadinessInputs {
        AppReadinessInputs(
            isInteractive: interactive, isCoveredByOverlay: overlay, hasSources: sources,
            hasCompletedFirstBuild: built, isAwaitingSeed: awaitingSeed
        )
    }

    @Test func nothingUnderSplashOnboardingOrReset() {
        #expect(AppReadyMarker.reason(for: inputs(interactive: false)) == nil)
        #expect(AppReadyMarker.reason(for: inputs(interactive: false, sources: false)) == nil)
    }

    @Test func nothingUnderImportOrSourceSwitchOverlay() {
        #expect(AppReadyMarker.reason(for: inputs(overlay: true)) == nil)
        #expect(AppReadyMarker.reason(for: inputs(overlay: true, sources: false)) == nil)
    }

    @Test func contentOnlyAfterTheCompleteFirstBuild() {
        #expect(AppReadyMarker.reason(for: inputs(built: false)) == nil)
        #expect(AppReadyMarker.reason(for: inputs()) == .content)
    }

    @Test func provisionalEmptyStateOfTheTestDataSeedDoesNotCount() {
        #expect(AppReadyMarker.reason(for: inputs(sources: false, awaitingSeed: true)) == nil)
        #expect(AppReadyMarker.reason(for: inputs(sources: false)) == .emptyState)
    }

    /// Ablauf eines Starts: gesperrt → frei mit unfertigem Aufbau → fertig → späterer Wechsel.
    /// Genau eine Meldung, beim ersten „fertig und sichtbar".
    @Test func exactlyOneReportAcrossALaunchSequence() {
        let marker = AppReadyMarker()
        let sequence = [
            inputs(interactive: false, built: false),
            inputs(built: false),
            inputs(),
            inputs(overlay: true),
            inputs()
        ]
        let fired = sequence.compactMap { state in
            AppReadyMarker.reason(for: state).map { marker.markReady($0, processStart: nil) }
        }
        #expect(fired == [true, false])
    }

    // MARK: - Aufbau mit abgeschlossenen Entdecken-Daten

    /// Früher Aufbau vor Entdecken fertig → Entdecken fertig → neuer Aufbau läuft noch: keine
    /// Bereitschaft. Erst wenn der Aufbau mit Entdecken-Stand 1 fertig ist, genau eine Meldung.
    @Test func earlyBuildBeforeDiscoverDoesNotCount() {
        var readiness = HomeBuildReadiness()
        readiness.buildFinished(discoverRunsAtStart: 0)   // früher Aufbau, Entdecken noch offen
        #expect(!readiness.isComplete)
        // Entdecken schließt ab; der dadurch angestoßene Aufbau läuft noch → weiterhin nichts.
        #expect(AppReadyMarker.reason(for: inputs(built: readiness.isComplete)) == nil)
        readiness.buildFinished(discoverRunsAtStart: 1)   // Aufbau mit Entdecken-Daten fertig
        #expect(readiness.isComplete)
        #expect(AppReadyMarker.reason(for: inputs(built: readiness.isComplete)) == .content)
    }

    /// Ein später fertiger, älterer Aufbau setzt den erreichten Stand nicht zurück.
    @Test func olderBuildFinishingLateKeepsTheReachedState() {
        var readiness = HomeBuildReadiness()
        readiness.buildFinished(discoverRunsAtStart: 2)
        readiness.buildFinished(discoverRunsAtStart: 0)
        #expect(readiness.isComplete)
        #expect(readiness.completedBuildDiscoverRuns == 2)
    }
}
