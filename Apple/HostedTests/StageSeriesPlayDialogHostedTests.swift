import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
extension StageSeriesPlayHomeHostedTests {
    @Test func cancellingAContinueWatchingChoiceDoesNotBlockLaterSeriesStarts() async throws {
        for withChoice in [false, true] {
            let hands = Hands()
            let dependencies = withChoice ? openEpisode : Fixtures.dependencies()
            let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: dependencies)
            defer { bed.tearDown() }
            #expect(await ready(bed, hands))
            hands.rebuild?.stage.openContinueChoice("w1")
            #expect(await waitForTargets(hands) { $0.episode == "w1" } != nil, "Weiterschauen-Dialog offen")
            try await Task.sleep(for: .milliseconds(150)) // der Dialog ist sichtbar, bevor er geschlossen wird
            hands.rebuild?.stage.closeChoice()
            #expect(await waitForTargets(hands) { $0.episode == nil } != nil, "Abbrechen verbraucht das Ziel der geschlossenen Instanz")
            #expect(await tapWhenReady("xs-1", hands: hands), "Bühne: \(bed.trace) Auslöser: \(HomeRebuildProbe.startedIdentities[bed.sceneID] ?? [])")
            if withChoice {
                #expect(await waitForTargets(hands) { $0.episode == "102" } != nil, "Startwahl der Bühne öffnet erneut")
                try await Task.sleep(for: .milliseconds(150))
                hands.rebuild?.stage.closeChoice()
                _ = await waitForTargets(hands) { $0.episode == nil }
            } else {
                _ = await waitForTargets(hands) { _ in !hands.started.isEmpty }
                #expect(hands.started == ["101/fromStart"], "Serienstart nach Abbruch: \(hands.started)")
            }
            #expect(hands.holds == [true, false], "Rotation frei (Startwahl: \(withChoice)): \(hands.holds)")
            await bed.close()
        }
    }

    @Test func confirmingAContinueWatchingChoiceStillStartsItsEpisode() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies())
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        hands.rebuild?.stage.openContinueChoice("w1")
        #expect(await waitForTargets(hands) { $0.episode == "w1" } != nil)
        hands.rebuild?.stage.answerChoice(.fromStart)
        #expect(hands.started == ["w1/fromStart"], "Weiterschauen unverändert: \(hands.started)")
        #expect(hands.rebuild?.targets().episode == nil)
        await bed.close()
    }

    @Test func aForeignTargetBlocksTheAdoptionBeforeTheObserverRuns() async throws {
        let hands = Hands()
        let box = StageSeriesPlayProbeBox()
        box.close()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies(box: box))
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(hands.rebuild?.stage.permitsNow("xs-1") == true)
        #expect(tap("xs-1", hands: hands))
        hands.rebuild?.stage.setForeignDetail()
        #expect(hands.rebuild?.stage.permitsNow("xs-1") == false, "Die Schreibstelle sieht das fremde Ziel sofort")
        box.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(hands.started.isEmpty, "kein Player: \(hands.started)")
        #expect(hands.rebuild?.targets().series == "other" && hands.rebuild?.targets().episode == nil, "das fremde Detail bleibt")
        #expect(hands.holds == [true, false])
        await bed.close()
    }

    @Test func aForeignTargetBlocksTheStartChoiceAnswerBeforeTheObserverRuns() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: openEpisode)
        defer { bed.tearDown() }
        #expect(await openChoice(hands, bed))
        // Setzen und Antworten ohne Zwischenpause: Der Beobachter hat noch nicht gelaufen.
        hands.rebuild?.stage.setForeignDetail()
        hands.rebuild?.stage.answerChoice(.automatic)
        #expect(hands.started.isEmpty, "kein Player nach fremdem Ziel: \(hands.started)")
        #expect(hands.rebuild?.targets().series == "other" && hands.rebuild?.targets().episode == nil)
        #expect(hands.holds == [true, false])
        await bed.close()
    }

    @Test func openingCustomizeEndsAPendingOrderForPlayerAndDetailFallbackAlike() async throws {
        for (label, list) in [("spielbare Folge", Fixtures.info() as XtreamSeriesInfo?), ("Detail-Rückfall", nil)] {
            let hands = Hands()
            let box = StageSeriesPlayProbeBox()
            box.close()
            let bed = try await bed(
                StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies(list: list, box: box)
            )
            defer { bed.tearDown() }
            #expect(await ready(bed, hands))
            #expect(tap("xs-1", hands: hands))
            hands.rebuild?.stage.openCustomize()
            #expect(hands.holds == [true, false], "Rotation sofort frei (\(label)): \(hands.holds)")
            #expect(hands.rebuild?.stage.permitsNow("xs-1") == false, "das offene Blatt ist ein fremdes Ziel (\(label))")
            box.open()
            try await Task.sleep(for: .milliseconds(300))
            #expect(hands.started.isEmpty && hands.rebuild?.targets() == HomeTitleListProbe.Targets(),
                    "weder Player noch Startwahl noch Detail (\(label)): \(String(describing: hands.rebuild?.targets()))")
            await bed.close()
        }
    }

    @Test func aLockEpochChangeClosesTheStageChoiceVisiblyAndANewStartWorks() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: openEpisode, pin: true)
        defer { bed.tearDown() }
        #expect(await openChoice(hands, bed))
        try await Task.sleep(for: .milliseconds(150))
        // Entsperren wechselt die Sperr-Epoche: Der Beobachter beendet den Auftrag.
        let verdict = await bed.model?.verify(try #require(ParentalPIN("1234")))
        #expect(verdict != nil)
        #expect(await waitForTargets(hands) { $0.episode == nil } != nil, "Ziel leer")
        #expect(hands.rebuild?.stage.isChoiceShown() == false, "Dialog sichtbar geschlossen")
        #expect(hands.holds == [true, false])
        #expect(await tapWhenReady("xs-1", hands: hands), "Bühne: \(bed.trace) Auslöser: \(HomeRebuildProbe.startedIdentities[bed.sceneID] ?? [])")
        #expect(await waitForTargets(hands) { $0.episode != nil } != nil, "erneuter Start gelingt")
        await bed.close()
    }
}
#endif
