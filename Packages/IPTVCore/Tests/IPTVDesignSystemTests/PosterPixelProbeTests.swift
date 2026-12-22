import Testing
@testable import IPTVDesignSystem

@Suite struct PosterPixelProbeTests {

    @Test func aFlushKeepsMemoryAndNetworkApart() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        await probe.record(.memory, milliseconds: 0)
        await probe.record(.memory, milliseconds: 1)
        await probe.record(.network, milliseconds: 90)

        let report = try #require(await probe.flush())
        #expect(report.counts[.memory] == 2)
        #expect(report.counts[.network] == 1)
        #expect(report.p50Milliseconds[.network] == 90)
        #expect(report.logMessage.hasPrefix("poster-pixels "))
        #expect(report.logMessage.contains("pass=0"))
        #expect(report.logMessage.contains("memory=2"))
        #expect(!report.logMessage.contains("http"))
    }

    @Test func aFailedLoadHasItsOwnBucket() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        await probe.record(.failed, milliseconds: 240)
        let report = try #require(await probe.flush())
        #expect(report.counts[.failed] == 1)
        #expect(report.p50Milliseconds[.failed] == 240)
        #expect(report.logMessage.contains("failed=1"))
        #expect(report.logMessage.contains("failedP50=240"))
    }

    /// Kumulativer Zwischenstand wie in der URL-Sonde: Die Schwelle verwirft
    /// keine Rohdauern; der Durchgangs-Flush trägt das Perzentil über alle Proben.
    @Test func aSnapshotAtTheThresholdKeepsThePassWideDurations() async throws {
        let probe = PosterPixelProbe(flushCount: 2)
        await probe.record(.network, milliseconds: 10)
        await probe.record(.network, milliseconds: 20)
        await probe.record(.network, milliseconds: 30)

        let report = try #require(await probe.flush())
        #expect(report.counts[.network] == 3)
        #expect(report.p50Milliseconds[.network] == 20)
        #expect(await probe.flush() == nil)
    }

    @Test func aLateSampleStaysWithTheRotatedPass() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        let generation = await probe.currentGeneration
        await probe.record(.network, milliseconds: 90, generation: generation)
        let previous = await probe.rotate()
        await probe.record(.cancelled, milliseconds: 4, generation: generation)
        await probe.record(.memory, milliseconds: 0)

        let previousReport = try #require(await probe.flush(generation: previous))
        #expect(previousReport.counts[.network] == 1)
        #expect(previousReport.counts[.cancelled] == 1)
        #expect(previousReport.counts[.memory] == nil)

        let currentReport = try #require(await probe.flush())
        #expect(currentReport.counts[.memory] == 1)
        #expect(currentReport.counts[.network] == nil)
    }

    @Test func anEmptyDecodeCountsAsCancelledWhenTheParentWasCancelled() {
        #expect(PosterPixelSource.afterEmptyDecode(cancelled: true) == .cancelled)
        #expect(PosterPixelSource.afterEmptyDecode(cancelled: false) == .failed)
    }

    @Test func aLaterFlushOfAnOlderPassDoesNotReopenANewerSealedPass() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        let first = await probe.currentGeneration
        _ = await probe.rotate()
        let second = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: second)
        _ = await probe.rotate()
        _ = try #require(await probe.flush(generation: second))
        _ = await probe.flush(generation: first)
        await probe.record(.cancelled, milliseconds: 99, generation: second)
        #expect(await probe.flush(generation: second) == nil)
    }

    @Test func anUnsealedOlderPassStillAcceptsLateSamples() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        let first = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: first)
        _ = await probe.rotate()
        _ = await probe.rotate()
        await probe.record(.cancelled, milliseconds: 1, generation: first)

        let firstReport = try #require(await probe.flush(generation: first))
        #expect(firstReport.counts[.network] == 1)
        #expect(firstReport.counts[.cancelled] == 1)
    }

    @Test func aSampleAfterThePassWasFlushedIsDropped() async throws {
        let probe = PosterPixelProbe(flushCount: 100)
        let generation = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: generation)
        let previous = await probe.rotate()
        _ = try #require(await probe.flush(generation: previous))
        await probe.record(.cancelled, milliseconds: 99, generation: generation)
        #expect(await probe.flush(generation: previous) == nil)
        #expect(await probe.flush() == nil)
    }
}
