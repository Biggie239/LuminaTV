import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-930 D2-3b: Die Tonzustimmung einer laufenden Übernahme gegen das **echte** Gate und den
/// **echten** Sitzungsrückruf. Nach einer veröffentlichten Pause fragt `requestPlay` die Sitzung; sie darf wegen des
/// angezeigten Pausenzustands nicht Nein sagen — maßgeblich sind Absicht, Fensterbindung, Besitz, Szene und Abdeckung.
@MainActor
@Suite("PlayerSessionModel – Archiv: Zustimmung nach bestätigter Pause")
struct PlayerSessionArchiveConsentResumeTests {
    private let minute: TimeInterval = 60

    /// B ist übernommen; das Gate steht in der Übernahmephase (Roh-`Playing`, Bild folgt) — mit dem Rückruf der Sitzung.
    private struct Rig {
        var gate = PlaybackRunGate()
        var run: PlaybackRunGate.RunID
        let ask: @MainActor () -> Bool
        var playOrders: Int = 0

        func stamp() -> VLC4SignalTranslator.Stamp { .init(epoch: gate.current?.epoch ?? 0, role: .active) }
    }

    private struct Setup {
        let fixture: ArchiveFixture
        let engine: FakeStandbyPlaybackEngine
        let rig: Rig
    }

    private func takenOver() async throws -> Setup {
        let fixture = try ArchiveFixture(programmeMinutes: 120, minutesIn: 30)
        _ = try await fixture.startLive()
        fixture.harness.factory.makesStandbyEngines = true
        let engine = try #require(try await fixture.startArchive() as? FakeStandbyPlaybackEngine)
        engine.acceptsSeamlessContinuation = true
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionWaitUntil("B vorbereitet") { fixture.model.archiveRuntime.seamless.standby.openEpoch != nil }
        engine.markStandbyReady()
        engine.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("übernommen") { fixture.model.archiveRuntime.seamless.window?.fromStandby == true }
        let ask = try #require(engine.consentCallback)
        var gate = PlaybackRunGate()
        let begun = gate.begin(.takeover, generation: 1)
        let started = try #require(begun)
        _ = gate.receive(.playing, stamp: .init(epoch: started.runID.epoch, role: .active))
        let rig = Rig(gate: gate, run: started.runID, ask: ask)
        return Setup(fixture: fixture, engine: engine, rig: rig)
    }

    /// Wie die Engine: Eine Anfrage geht an den Sitzungsrückruf, die Antwort kommt mit Ticket und Lauf zurück.
    private func answer(_ rig: inout Rig, _ orders: [PlaybackRunGate.Order]) -> [PlaybackRunGate.Order] {
        var all = orders
        var queue = orders
        while let ticket = queue.compactMap({ order -> PlaybackRunGate.HandoffTicket? in
            if case .requestAudioConsent(let t) = order { return t } else { return nil }
        }).last {
            queue = rig.gate.audioConsent(rig.ask() ? .granted : .denied, ticket: ticket, for: rig.run)
            all += queue
        }
        rig.playOrders += all.filter { $0 == .sendPlay }.count
        return all
    }

    /// Die Sitzung zeigt eine bestätigte Pause an (Absicht „pausiert“, Engine pausiert, `.paused` kommt zurück).
    private func publishPause(_ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine) async {
        fixture.model.setPlaybackIntent(.paused)
        engine.pause()
        await fixture.deliver(.paused, to: engine)
    }

    @Test("Pause in der Übernahme → `.paused` veröffentlicht → Play: Ja, genau ein Wiedergabebefehl, `.playing` erst mit Roh-Playing")
    func playAfterPublishedPauseIsConsented() async throws {
        let setup = try await takenOver()
        let (fixture, engine) = (setup.fixture, setup.engine)
        var rig = setup.rig
        _ = rig.gate.requestPause()
        _ = rig.gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1), outputGrew: true), for: rig.run)
        let pausedOrders = rig.gate.receive(.paused, stamp: rig.stamp())
        #expect(pausedOrders.contains(.publish(.paused)))
        await publishPause(fixture, engine)
        #expect(fixture.model.playbackState == .paused, "die Pause ist angezeigt")

        fixture.model.togglePlayback()
        #expect(fixture.model.playbackIntent == .playing)
        let orders = answer(&rig, rig.gate.requestPlay())

        #expect(orders.filter { $0 == .sendPlay }.count == 1, "genau ein Wiedergabebefehl")
        #expect(orders.contains(.setAudioMuted(false)))
        #expect(!orders.contains(.publish(.playing)) && !orders.contains(.startWallClock), "noch kein Roh-Playing")
        let raw = rig.gate.receive(.playing, stamp: rig.stamp())
        #expect(raw.contains(.publish(.playing)) && raw.contains(.startWallClock), "erst mit Roh-Playing")
        await fixture.finish()
    }

    @Test("Nach vorheriger Ablehnung und bestätigter Pause fragt Play neu — mit aufgehobener Abdeckung Ja, ein Wiedergabebefehl")
    func playAfterDenialAndPublishedPauseIsConsented() async throws {
        let setup = try await takenOver()
        let (fixture, engine) = (setup.fixture, setup.engine)
        var rig = setup.rig
        fixture.model.applyParentalCover(true)
        let withPicture = rig.gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1), outputGrew: true), for: rig.run)
        let denied = answer(&rig, withPicture)
        #expect(!denied.contains(.sendPlay) && !denied.contains(.publish(.playing)), "Ablehnung: stumm und angehalten")
        _ = rig.gate.receive(.paused, stamp: rig.stamp())
        await fixture.deliver(.paused, to: engine)
        #expect(fixture.model.playbackState == .paused)

        fixture.model.applyParentalCover(false)
        #expect(fixture.model.playbackIntent == .playing)
        let orders = answer(&rig, rig.gate.requestPlay())

        #expect(orders.filter { $0 == .sendPlay }.count == 1)
        #expect(orders.contains(.setAudioMuted(false)))
        #expect(!orders.contains(.publish(.playing)))
        await fixture.finish()
    }

    @Test("Bei weiter aktiver Abdeckung bleibt Play abgelehnt — stumm, kein Wiedergabebefehl")
    func playUnderCoverStaysRefused() async throws {
        let setup = try await takenOver()
        let (fixture, engine) = (setup.fixture, setup.engine)
        var rig = setup.rig
        _ = rig.gate.requestPause()
        _ = rig.gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1), outputGrew: true), for: rig.run)
        _ = rig.gate.receive(.paused, stamp: rig.stamp())
        await publishPause(fixture, engine)
        fixture.model.applyParentalCover(true)
        fixture.model.setPlaybackIntent(.playing)

        let orders = answer(&rig, rig.gate.requestPlay())

        #expect(!orders.contains(.sendPlay) && !orders.contains(.setAudioMuted(false)))
        #expect(rig.gate.audioHeld)
        await fixture.finish()
    }

    @Test("Ein abgelöstes Fenster lehnt auch nach einer bestätigten Pause ab")
    func playAfterSupersededWindowIsRefused() async throws {
        let setup = try await takenOver()
        let (fixture, engine) = (setup.fixture, setup.engine)
        var rig = setup.rig
        _ = rig.gate.requestPause()
        _ = rig.gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1), outputGrew: true), for: rig.run)
        _ = rig.gate.receive(.paused, stamp: rig.stamp())
        await publishPause(fixture, engine)
        fixture.model.setPlaybackIntent(.playing)
        fixture.model.invalidateArchiveSeamless()

        let orders = answer(&rig, rig.gate.requestPlay())

        #expect(!orders.contains(.sendPlay) && !orders.contains(.setAudioMuted(false)))
        await fixture.finish()
    }

    @Test("Ohne Absicht „spielen“ gibt es keine Zustimmung, auch ohne angezeigte Pause")
    func consentNeedsThePlayIntent() async throws {
        let setup = try await takenOver()
        let (fixture, rig) = (setup.fixture, setup.rig)
        fixture.model.setPlaybackIntent(.paused)
        #expect(rig.ask() == false)
        fixture.model.setPlaybackIntent(.playing)
        #expect(rig.ask() == true)
        await fixture.finish()
    }
}
