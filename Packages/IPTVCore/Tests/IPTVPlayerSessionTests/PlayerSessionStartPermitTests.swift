import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3b: Die Startfreigabe der Sitzung. Jeder Port-Aufruf eines gebundenen Starts trägt die Freigabe der
/// Bindung; jeder Entwerter widerruft sie synchron; der Fake verbucht Wirkungen nur unter gültiger Freigabe.
///
/// **Namensliste dieser Datei:**
/// - `T6`  `aPortCallInFlightHasNoEffectOnceTheStartIsInvalidated` (4 Ports × 4 Entwerter)
/// - `T7`  `everySynchronousInvalidatorRevokesThePermitAtOnce`, `aDisplacementRevokesThePermit`,
///         `aCommittedZapRevokesThePermit`, `aNewAttemptRevokesThePermitOfTheOldOne`
/// - `T7b` `aStartInAnAlreadyCancelledTaskHasNoEffect`
/// - `T8`  `aFilmStartPassesARevocablePermitToEveryPort`, `aFilmStartWithARefusedHoldStillPlays`,
///         `aSeriesStartWithoutAccessCarriesABoundPermit`
@MainActor
@Suite("PlayerSessionModel – Startfreigabe")
struct PlayerSessionStartPermitTests {

    enum Port: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case assessment, hold, yieldForeignDownload, yieldForeignPlayback

        var testDescription: String { rawValue }
    }

    enum Invalidator: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case lock, switchEpisode, retry, cancel

        var testDescription: String { rawValue }
    }

    private static let account = "konto"

    private static func foreign(_ kind: ForeignOccupantKind) -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: .single(account: account), ownHoldCount: 0, transfer: nil,
            foreign: .init(kind: kind, deviceName: "iPad")
        )
    }

    // MARK: - T6

    /// **T6:** Ein Port-Aufruf, der bei der Entwertung schon läuft, hat im Fake keine Wirkung, und es entsteht
    /// keine neue Engine. Seit B-931 auch ohne Zugang zu den Abschnittsmarken.
    @Test("T6) kein Port wirkt nach der Entwertung des Starts", arguments: Port.allCases, Invalidator.allCases)
    func aPortCallInFlightHasNoEffectOnceTheStartIsInvalidated(port: Port, invalidator: Invalidator) async throws {
        for withAccess in [true, false] {
            try await assertNoPortEffectAfterInvalidation(port: port, invalidator: invalidator, withAccess: withAccess)
        }
    }

    private func assertNoPortEffectAfterInvalidation(
        port: Port, invalidator: Invalidator, withAccess: Bool
    ) async throws {
        let session = try await SegmentSession.start(withAccess: withAccess, answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        await holder.setGrants(true)
        let gate = SessionTestSignal()
        let model = session.model
        let before = await effectCount(port, holder: holder)
        await arm(port, holder: holder, gate: gate)

        let second = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        try await waitForEntry(port, holder: holder, model: model)
        apply(invalidator, to: session, second: second)
        await gate.open()
        await second.value
        await sessionDrain()

        #expect(await effectCount(port, holder: holder) == before, "Nach der Entwertung wirkt der Port nicht mehr.")
        #expect(session.harness.factory.engines.count == 1)
        await session.run.value
    }

    /// Wie viele Wirkungen dieser Port bisher verbucht hat (nur unter gültiger Freigabe). Früher gelegene Ports
    /// desselben Starts sind noch gültig gewesen und zählen hier nicht.
    private func effectCount(_ port: Port, holder: FakeSourceHolder) async -> Int {
        switch port {
        case .assessment: await holder.assessEffects.count
        case .hold: await holder.beginEffects.count
        case .yieldForeignDownload, .yieldForeignPlayback: await holder.yieldEffects.count
        }
    }

    private func arm(_ port: Port, holder: FakeSourceHolder, gate: SessionTestSignal) async {
        switch port {
        case .assessment: await holder.holdNextAssessment(at: gate)
        case .hold: await holder.setNextBeginGate(gate)
        case .yieldForeignDownload:
            await holder.setAssessment(Self.foreign(.download))
            await holder.setNextYieldGate(gate)
        case .yieldForeignPlayback:
            await holder.setAssessment(Self.foreign(.playback))
            await holder.setNextYieldGate(gate)
        }
    }

    private func waitForEntry(_ port: Port, holder: FakeSourceHolder, model: PlayerSessionModel) async throws {
        switch port {
        case .assessment: await sessionWaitUntil("Auskunft läuft") { await holder.assessCalls == 2 }
        case .hold: await sessionWaitUntil("Erwerb läuft") { await holder.beginCalls.count == 2 }
        case .yieldForeignDownload: await sessionWaitUntil("Bitte läuft") { await holder.yieldCalls.count == 1 }
        case .yieldForeignPlayback:
            await sessionWaitUntil("Hinweis steht") { model.foreignStartRequest != nil }
            let request = try #require(model.foreignStartRequest)
            model.answerForeignStartRequest(id: request.id, confirmed: true)
            await sessionWaitUntil("Bitte läuft") { await holder.yieldCalls.count == 1 }
        }
    }

    private func apply(_ invalidator: Invalidator, to session: SegmentSession, second: Task<Void, Never>) {
        switch invalidator {
        case .lock: session.model.terminateForParentalLock()
        case .switchEpisode: session.model.switchEpisode(to: session.episodeB)
        case .retry: session.model.retryPlayback()
        case .cancel: second.cancel()
        }
    }

    // MARK: - T7

    enum SyncInvalidator: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case lock, switchEpisode, retry, inPlaceZap

        var testDescription: String { rawValue }
    }

    /// **T7:** Jeder synchrone Entwerter macht die Freigabe sofort ungültig — ohne `await` dazwischen.
    @Test("T7) jeder Entwerter widerruft die Freigabe synchron", arguments: SyncInvalidator.allCases)
    func everySynchronousInvalidatorRevokesThePermitAtOnce(invalidator: SyncInvalidator) async throws {
        let session = try await SegmentSession.start(answer: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let model = session.model
        let permit = try #require(model.segmentRuntime.attempt?.token.startPermit)
        #expect(permit.isValid)

        switch invalidator {
        case .lock: model.terminateForParentalLock()
        case .switchEpisode: model.switchEpisode(to: session.episodeB)
        case .retry: model.retryPlayback()
        case .inPlaceZap:
            let media = model.playbackMediaItem(for: URL(string: "https://example.invalid/x.ts")!, requestHints: nil)
            _ = model.beginInPlaceZap(with: session.engine, mediaItem: media)
        }

        #expect(permit.isValid == false)
        session.engine.finishStateStream()
        await session.run.value
    }

    @Test("T7) die Verdrängung widerruft die Freigabe")
    func aDisplacementRevokesThePermit() async throws {
        let session = try await SegmentSession.start(answer: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let permit = try #require(session.model.segmentRuntime.attempt?.token.startPermit)

        await session.displace()

        #expect(permit.isValid == false)
        await session.finish()
    }

    @Test("T7) der Wechsel des Senders widerruft die Freigabe")
    func aCommittedZapRevokesThePermit() async throws {
        let session = try await SegmentSession.start(answer: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let model = session.model
        let permit = try #require(model.segmentRuntime.attempt?.token.startPermit)
        let target = CachedChannelSnapshot(
            streamID: "202", name: "Nachbar", tvgID: nil,
            streamURL: "https://example.invalid/live/202.ts", kind: .live,
            containerExtension: "ts", sourceID: session.harness.source?.id
        )

        model.prepareCommittedZap(
            targetItem: session.episodeB, snapshot: target,
            stream: ResolvedStream(url: URL(string: "https://example.invalid/live/202.ts")!)
        )

        #expect(permit.isValid == false)
        session.engine.finishStateStream()
        await session.run.value
    }

    @Test("T7) ein neuer Versuch widerruft die Freigabe des alten und stellt eine neue aus")
    func aNewAttemptRevokesThePermitOfTheOldOne() async throws {
        let session = try await SegmentSession.start(answer: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let model = session.model
        let old = try #require(model.segmentRuntime.attempt?.token.startPermit)

        model.prepareForNewPlaybackAttempt()

        #expect(old.isValid == false)
        let fresh = try #require(model.segmentRuntime.attempt?.token.startPermit)
        #expect(fresh.isValid)
        session.engine.finishStateStream()
        await session.run.value
    }

    // MARK: - T7b

    /// **T7b:** Ein Start in einem bereits abgebrochenen Task wirkt nicht: Der Abbruchhandler widerruft sofort.
    @Test("T7b) ein Start in einem bereits abgebrochenen Task hat keine Wirkung")
    func aStartInAnAlreadyCancelledTaskHasNoEffect() async throws {
        let session = try await SegmentSession.start(answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        let before = await (holder.assessEffects.count, holder.beginEffects.count, holder.yieldEffects.count)
        let model = session.model
        let gate = SessionTestSignal()

        let second = Task { @MainActor in
            await gate.wait()
            await model.resolveAndLoad(isAutoplayEnabled: false)
        }
        second.cancel()
        await gate.open()
        await second.value
        await sessionDrain()

        let after = await (holder.assessEffects.count, holder.beginEffects.count, holder.yieldEffects.count)
        #expect(after == before)
        #expect(session.harness.factory.engines.count == 1)
        await session.run.value
    }

    // MARK: - T8

    /// **T8:** Seit B-931 trägt auch ein Film an jedem Port eine widerrufbare, gültige Freigabe (keine `.unconditional`
    /// mehr). Nach der Übernahme der Engine ist sie abgegeben: Ein späterer Sitzungsbefehl entwertet sie nicht mehr.
    @Test("T8) ein ungebundener Start (Film) reicht an jeden Port eine widerrufbare Freigabe")
    func aFilmStartPassesARevocablePermitToEveryPort() async throws {
        // A spielt ohne Sperre; erst der zweite Start erwirbt eine (sonst übernähme er die erste).
        let session = try await SegmentSession.start(kind: .vod, withAccess: false, answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        await holder.setGrants(true)
        await holder.setAssessment(Self.foreign(.download))
        await holder.setYieldOutcome(.granted)
        let model = session.model

        let second = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweiter Start erwirbt") { await holder.beginCalls.count == 2 }
        await sessionWaitUntil("zweite Engine") { session.harness.factory.engines.count == 2 }
        // Erst nach der Übernahme ist die Freigabe abgegeben.
        await sessionWaitUntil("zweite Engine übernommen") { model.engine === session.harness.factory.engines.last }

        let allPermits = await holder.assessPermits + holder.beginPermits + holder.yieldPermits
        #expect(allPermits.count >= 5, "Zweimal Auskunft und Erwerb, einmal Bitte um Vorfahrt.")
        #expect(allPermits.allSatisfy { !$0.isUnconditional })

        let currentPermits = [
            try #require(await holder.assessPermits.last),
            try #require(await holder.beginPermits.last),
            try #require(await holder.yieldPermits.last)
        ]
        #expect(currentPermits.allSatisfy { !$0.isUnconditional && $0.isValid })
        #expect(model.segmentRuntime.attempt == nil)

        model.endEpisodeAttempt()
        #expect(currentPermits.allSatisfy { $0.isValid }, "Nach der Übernahme widerruft kein Sitzungsbefehl mehr.")

        session.harness.factory.engines.last?.finishStateStream()
        session.engine.finishStateStream()
        await second.value
        await session.run.value
    }

    /// `false` vom Erwerb heißt weiter: Start ohne Sperre — solange die Freigabe nicht widerrufen ist (B-931).
    @Test("T8) ein abgelehnter Erwerb lässt den ungebundenen Start (Film) ohne Sperre laufen")
    func aFilmStartWithARefusedHoldStillPlays() async throws {
        let session = try await SegmentSession.start(kind: .vod, withAccess: false, answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }

        let beginPermits = await session.harness.sourceHolder.beginPermits
        #expect(session.harness.factory.engines.count == 1)
        #expect(!beginPermits.isEmpty)
        #expect(beginPermits.allSatisfy { !$0.isUnconditional && $0.isValid })
        #expect(await session.harness.sourceHolder.endCalls.isEmpty)

        session.model.endEpisodeAttempt()
        #expect(beginPermits.allSatisfy { $0.isValid }, "Nach der Übernahme widerruft kein Sitzungsbefehl mehr.")

        session.engine.finishStateStream()
        await session.run.value
    }

    /// B-931: Eine Serienfolge ohne Zugang trägt die widerrufbare Freigabe ihrer Bindung an jeden Port; mit dem Ende
    /// der Bindung ist sie widerrufen.
    @Test("T8 neu) eine Serienfolge ohne Zugang reicht an jeden Port die Freigabe ihrer Bindung")
    func aSeriesStartWithoutAccessCarriesABoundPermit() async throws {
        let session = try await SegmentSession.start(withAccess: false, answer: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        let permits = await holder.assessPermits + holder.beginPermits
        #expect(!permits.isEmpty)
        #expect(permits.allSatisfy { !$0.isUnconditional && $0.isValid })
        #expect(await session.provider.calls.isEmpty)
        session.model.endEpisodeAttempt()
        #expect(permits.allSatisfy { !$0.isValid })
        session.engine.finishStateStream()
        await session.run.value
    }
}
