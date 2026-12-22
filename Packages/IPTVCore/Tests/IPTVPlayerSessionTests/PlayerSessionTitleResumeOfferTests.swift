import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P5e (Plan §29.7 KO1–KO8, §29.15 A10, D5): Film-Fortsetzangebot in der Sitzung — Veröffentlichung im selben
/// synchronen Zug wie `applyTitleStart`, Annahme (S-O), Verfall je Ursache, Ticket-Isolation bei A → B und PiP.
@MainActor
@Suite("PlayerSessionModel – Film-Fortsetzangebot (P5e)")
struct PlayerSessionTitleResumeOfferTests {
    private let source = makeSessionSource()

    private func snapshot(_ stream: String, position: Double, duration: Double = 6_000) async throws -> WatchProgressSnapshot {
        let container = try makeSessionContainer()
        try seedSessionProgress(
            streamID: stream, sourceID: source.id, position: position, duration: duration, in: container
        )
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: stream, sourceID: source.id, kind: .vod)
        )
    }

    private func offerReading(foreignPos: Double = 2_400, foreignDur: Double = 6_000, ownPos: Double = 300) async throws -> TitleStandReading {
        TitleStandReading(
            title: .foreign(try await snapshot("b", position: foreignPos, duration: foreignDur)),
            ownSnapshot: try await snapshot("a", position: ownPos, duration: 7_500)
        )
    }

    private struct FilmWorld {
        let harness: SessionHarness
        let control: TitleStandControl
        let engine: FakePlaybackEngine
        let run: Task<Void, Never>
    }

    private func startFilm(
        reading: TitleStandReading, targetDuration: Double? = 7_500, hold: SessionTestSignal? = nil
    ) async throws -> FilmWorld {
        let control = TitleStandControl(reading: reading)
        if let hold { control.plans = [.init(hold: hold)] }
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id),
            source: source, resumePolicy: .automatic, titleResume: control.access
        )
        try seedSessionSource(source, in: harness.container)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine gebaut") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = targetDuration.map { PlaybackTime(position: 0, duration: $0) }
        return FilmWorld(harness: harness, control: control, engine: engine, run: run)
    }

    @Test func ko1AngebotBeiAbweichenderLaengeUndBekannterZieldauerMitEigenemStart() async throws {
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Angebot veröffentlicht") { world.harness.model.presentedTitleResumeOffer != nil }
        let offer = try #require(world.harness.model.presentedTitleResumeOffer)
        #expect(world.engine.seekCalls == [300], "eigener Stand startet sofort")
        #expect(offer.seconds == 2_400 && offer.displaySeconds == 2_400)
        #expect(world.harness.model.activeTitleResumeOffer == offer)
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func ko2AnnahmeSpringtSynchronUndVerbrauchtDasAngebotEinmalig() async throws {
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Angebot sichtbar") { world.harness.model.presentedTitleResumeOffer != nil }
        let offer = try #require(world.harness.model.presentedTitleResumeOffer)
        #expect(world.harness.model.acceptTitleResumeOffer(offer.ticket) == true)
        #expect(world.engine.seekCalls == [300, 2_400])
        #expect(world.harness.model.presentedTitleResumeOffer == nil)
        // Doppeltipp bleibt wirkungslos.
        #expect(world.harness.model.acceptTitleResumeOffer(offer.ticket) == false)
        #expect(world.engine.seekCalls == [300, 2_400])
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func ko3ZeitablaufNachFuenfzehnSekundenEntwertetDasAngebot() async throws {
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Ablauf-Task wartet") {
            let calls = await world.harness.sleeper.calls
            return world.harness.model.presentedTitleResumeOffer != nil
                && calls.contains(PlayerSessionModel.titleResumeOfferDuration)
        }
        let offer = try #require(world.harness.model.presentedTitleResumeOffer)
        await world.harness.sleeper.release()
        await sessionWaitUntil("Angebot abgelaufen") { world.harness.model.presentedTitleResumeOffer == nil }
        #expect(world.harness.model.acceptTitleResumeOffer(offer.ticket) == false)
        #expect(world.engine.seekCalls == [300])
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func ko4VerfallBeiEigenemSpulenPiPUndAbdeckung() async throws {
        // Eigenes Spulen
        let w1 = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        w1.engine.emit(.playing)
        await sessionWaitUntil("Angebot 1") { w1.harness.model.presentedTitleResumeOffer != nil }
        w1.harness.model.noteUserSeek()
        #expect(w1.harness.model.presentedTitleResumeOffer == nil)
        w1.engine.finishStateStream(); await w1.run.value

        // Bild-in-Bild
        let w2 = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        w2.engine.emit(.playing)
        await sessionWaitUntil("Angebot 2") { w2.harness.model.presentedTitleResumeOffer != nil }
        w2.harness.model.notePiPActive(true)
        #expect(w2.harness.model.presentedTitleResumeOffer == nil)
        w2.engine.finishStateStream(); await w2.run.value

        // Abdeckung durch Jugendschutz
        let w3 = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        w3.engine.emit(.playing)
        await sessionWaitUntil("Angebot 3") { w3.harness.model.presentedTitleResumeOffer != nil }
        w3.harness.model.applyParentalCover(true)
        #expect(w3.harness.model.presentedTitleResumeOffer == nil)
        w3.engine.finishStateStream(); await w3.run.value
    }

    @Test func ko5SperrKatalogOderTorwechselEntwertetSynchronVorJederAnnahme() async throws {
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Angebot sichtbar") { world.harness.model.presentedTitleResumeOffer != nil }
        let offer = try #require(world.harness.model.presentedTitleResumeOffer)
        world.control.revision += 1
        // J12 / KO-H3: Live-Prüfung liefert sofort nil, noch bevor revalidate gerufen wurde.
        #expect(world.harness.model.activeTitleResumeOffer == nil)
        #expect(world.harness.model.acceptTitleResumeOffer(offer.ticket) == false)
        #expect(world.harness.model.presentedTitleResumeOffer == nil)
        #expect(world.engine.seekCalls == [300])
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func ko6ZweitesAngebotErsetztErstesAlteRueckrufeBeruehrenBNichtA10() async throws {
        let world = try await startFilm(reading: try await offerReading(foreignPos: 2_400), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Angebot A sichtbar") { world.harness.model.presentedTitleResumeOffer != nil }
        let offerA = try #require(world.harness.model.presentedTitleResumeOffer)

        // Zweiter Versuch (Retry) erzeugt Angebot B mit neuer Ticketnummer.
        let run2 = Task { @MainActor in await world.harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Zweite Engine gebaut") { world.harness.factory.engines.count == 2 }
        let engine2 = world.harness.factory.engines[1]
        engine2.playbackTime = PlaybackTime(position: 0, duration: 7_500)
        engine2.emit(.playing)
        await sessionWaitUntil("Angebot B sichtbar") {
            world.harness.model.presentedTitleResumeOffer != nil
                && world.harness.model.presentedTitleResumeOffer?.ticket != offerA.ticket
        }
        let offerB = try #require(world.harness.model.presentedTitleResumeOffer)
        #expect(offerB.ticket != offerA.ticket)

        // A10: Verfall, Schließen und Annahme von A berühren B nicht.
        world.harness.model.expireTitleResumeOffer(ticket: offerA.ticket)
        world.harness.model.dismissTitleResumeOffer(offerA.ticket)
        #expect(world.harness.model.acceptTitleResumeOffer(offerA.ticket) == false)
        #expect(world.harness.model.presentedTitleResumeOffer == offerB)

        // B selbst wirkt noch normal.
        #expect(world.harness.model.acceptTitleResumeOffer(offerB.ticket) == true)
        #expect(engine2.seekCalls == [300, 2_400])
        world.engine.finishStateStream(); engine2.finishStateStream()
        await world.run.value; await run2.value
    }

    @Test func ko7UnbekannteZieldauerOderPositionAmEndeKeinAngebot() async throws {
        let w1 = try await startFilm(reading: try await offerReading(), targetDuration: nil)
        w1.engine.emit(.playing)
        await sessionWaitUntil("Start ohne Dauer") { w1.engine.seekCalls == [300] }
        #expect(w1.harness.model.presentedTitleResumeOffer == nil)
        w1.engine.finishStateStream(); await w1.run.value

        let w2 = try await startFilm(reading: try await offerReading(foreignPos: 2_400), targetDuration: 2_200)
        w2.engine.emit(.playing)
        await sessionWaitUntil("Start mit Position hinter Ende") { w2.engine.seekCalls == [300] }
        #expect(w2.harness.model.presentedTitleResumeOffer == nil)
        w2.engine.finishStateStream(); await w2.run.value
    }

    @Test func ko8PiPUebergabeRaeumtDasAngebot() async throws {
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500)
        world.engine.emit(.playing)
        await sessionWaitUntil("Angebot sichtbar") { world.harness.model.presentedTitleResumeOffer != nil }
        world.harness.model.handleDisappear(isPiPActive: true)
        #expect(world.harness.model.presentedTitleResumeOffer == nil)
        world.engine.finishStateStream(); await world.run.value
    }
}

extension PlayerSessionTitleResumeOfferTests {
    @Test func ko9NativesAVKitSpulenEntwertetDasAngebotAlterEngineCallbackBeruehrtNeuesNicht() async throws {
        let avEngine = AVKitPlaybackEngine()
        let control = TitleStandControl(reading: try await offerReading())
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id),
            source: source, resumePolicy: .automatic, titleResume: control.access
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.customEngines = [avEngine]
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("AVKit-Engine installiert") { harness.model.engine === avEngine }
        // `installStartedEngine` muss `onExternalUserSeek` an die Sitzung gebunden haben.
        #expect(avEngine.onExternalUserSeek != nil)

        // Synchron ein Angebot für diese AVKit-Engine veröffentlichen (ohne echte Media-Dauer im Simulator).
        let mark = TitleStartMark(
            attemptID: harness.model.playbackAttemptID,
            item: harness.model.currentItem,
            engine: ObjectIdentifier(avEngine as AnyObject)
        )
        let entry = TitleEntryRef.film(sourceID: source.id, streamID: "a")
        let ticket = try #require(control.access.ticket(entry))
        harness.model.publishTitleResumeOffer(PendingTitleOffer(
            seconds: 2_400, mark: mark, entry: entry, stamp: ticket.stamp, access: control.access
        ))
        let offer = try #require(harness.model.presentedTitleResumeOffer)

        // Programmatischer Sprung darf das Angebot nicht abräumen; natives externes Spulen hingegen sofort.
        avEngine.seek(to: 300)
        #expect(harness.model.presentedTitleResumeOffer == offer)
        avEngine.onExternalUserSeek?()
        #expect(harness.model.presentedTitleResumeOffer == nil)
        #expect(harness.model.acceptTitleResumeOffer(offer.ticket) == false)

        avEngine.teardown()
        await run.value
    }

    @Test func ko10VerspaeteterFilmstartWaehrendPiPLegtKeinAngebotAnEigenerStartsprungBleibt() async throws {
        let hold = SessionTestSignal()
        let world = try await startFilm(reading: try await offerReading(), targetDuration: 7_500, hold: hold)
        world.engine.emit(.playing)
        await sessionWaitUntil("Titel-Leser angehalten") { world.control.readCalls == 1 }

        // PiP beginnt bei noch sichtbarer Sitzung, während der Titelstand noch gelesen wird.
        world.harness.model.notePiPActive(true)
        await hold.open()
        await sessionWaitUntil("Eigener Startsprung ausgeführt") { world.engine.seekCalls == [300] }
        #expect(world.harness.model.presentedTitleResumeOffer == nil, "kein Angebot während PiP anlegen")
        #expect(world.harness.model.activeTitleResumeOffer == nil)

        // Auch nach dem Ende von PiP taucht kein verspätetes Angebot auf.
        world.harness.model.notePiPActive(false)
        #expect(world.harness.model.presentedTitleResumeOffer == nil)
        #expect(world.harness.model.activeTitleResumeOffer == nil)

        world.engine.finishStateStream(); await world.run.value
    }

    @Test func ko11UngeklaerterAVKitZeitsprungSperrtAnnahmeSofortUndGibtNurBeiBestaetigterLandungFrei() async throws {
        let avEngine = AVKitPlaybackEngine()
        let control = TitleStandControl(reading: try await offerReading())
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id),
            source: source, resumePolicy: .automatic, titleResume: control.access
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.customEngines = [avEngine]
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("AVKit-Engine installiert") { harness.model.engine === avEngine }
        let item = try #require(avEngine.player.currentItem)
        let entry = TitleEntryRef.film(sourceID: source.id, streamID: "a")

        func publishFreshOffer() throws -> TitleResumeOffer {
            let mark = TitleStartMark(
                attemptID: harness.model.playbackAttemptID,
                item: harness.model.currentItem,
                engine: ObjectIdentifier(avEngine as AnyObject)
            )
            let ticket = try #require(control.access.ticket(entry))
            harness.model.publishTitleResumeOffer(PendingTitleOffer(
                seconds: 2_400, mark: mark, entry: entry, stamp: ticket.stamp, access: control.access
            ))
            return try #require(harness.model.presentedTitleResumeOffer)
        }

        // Fall 1: Unterbrochener Startsprung — Annahme ist schon vor `finished: false` gesperrt.
        let offer1 = try publishFreshOffer()
        let id1 = avEngine.beginProgrammaticSeek(for: item)
        avEngine.handleTimeJumped(for: item, currentSeconds: 1_200)
        #expect(harness.model.activeTitleResumeOffer == nil)
        #expect(harness.model.acceptTitleResumeOffer(offer1.ticket) == false)
        avEngine.completeProgrammaticSeek(id: id1, item: item, finished: false)
        #expect(harness.model.presentedTitleResumeOffer == nil)
        #expect(harness.model.acceptTitleResumeOffer(offer1.ticket) == false)

        // Fall 2: Unabhängige Meldung vor verspätetem regulärem Abschluss — Abweichung verwirft das Ticket.
        let offer2 = try publishFreshOffer()
        let id2 = avEngine.beginProgrammaticSeek(for: item)
        avEngine.handleTimeJumped(for: item, currentSeconds: 1_200)
        #expect(harness.model.acceptTitleResumeOffer(offer2.ticket) == false)
        avEngine.completeProgrammaticSeek(id: id2, item: item, finished: true, landedSeconds: 300)
        #expect(harness.model.presentedTitleResumeOffer == nil)
        #expect(harness.model.acceptTitleResumeOffer(offer2.ticket) == false)

        // Fall 3: Bestätigte eigene Landung gibt die vorübergehende Sperre wieder frei.
        let offer3 = try publishFreshOffer()
        let id3 = avEngine.beginProgrammaticSeek(for: item)
        avEngine.handleTimeJumped(for: item, currentSeconds: 300.2)
        #expect(harness.model.activeTitleResumeOffer == nil)
        #expect(harness.model.acceptTitleResumeOffer(offer3.ticket) == false)
        avEngine.completeProgrammaticSeek(id: id3, item: item, finished: true, landedSeconds: 300.0)
        #expect(harness.model.activeTitleResumeOffer == offer3)
        #expect(harness.model.acceptTitleResumeOffer(offer3.ticket) == true)
        #expect(harness.model.presentedTitleResumeOffer == nil)

        avEngine.teardown()
        await run.value
    }
}
