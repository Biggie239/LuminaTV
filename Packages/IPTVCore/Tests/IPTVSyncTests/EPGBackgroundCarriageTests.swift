import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 9, Plan §26.4 (Zustandsmaschine): reine Übergänge ohne Koordinator und ohne System.
@Suite struct EPGBackgroundCarriageTests {
    private static let id = "de.lokalwerk.iptv.ios.epgsync.TEST"

    /// Eine Maschine mit angemeldeter und angehängter Kennung im Vordergrund.
    private func carried() -> EPGBackgroundCarriage {
        var carriage = EPGBackgroundCarriage()
        carriage.registered(Self.id)
        let result1 = carriage.carrierAttached(Self.id, hasLeases: true)
        #expect(result1)
        return carriage
    }

    // MARK: - enterBackground

    @Test func anEligibleRequestWithoutCarrierEndsLikeToday() {
        var carriage = EPGBackgroundCarriage()
        let result2 = carriage.enterBackground()
        #expect(result2 == .endAll, "ohne Träger endet alles — der heutige Weg (E-3)")
        var registeredOnly = EPGBackgroundCarriage()
        registeredOnly.registered(Self.id)
        let result3 = registeredOnly.enterBackground()
        #expect(result3 == .endAll, "angemeldet, aber noch nicht gestartet: kein Träger")
    }

    @Test func aCarrierKeepsTheCarriedRunsInTheBackground() {
        var carriage = carried()
        let result4 = carriage.enterBackground()
        #expect(result4 == .endUncarried)
        #expect(carriage.carrier == Self.id)
        carriage.enterForeground()
        #expect(carriage.isBackground == false)
        #expect(carriage.carrier == Self.id, "der Vordergrund ändert den Träger nicht")
    }

    // MARK: - carrierAttached

    @Test func aCarrierIsOnlyAcceptedInTheForegroundWithACurrentIDAndOpenLeases() {
        var plain = EPGBackgroundCarriage()
        plain.registered(Self.id)
        let result5 = plain.carrierAttached("fremd", hasLeases: true)
        #expect(result5 == false, "fremde Kennung")
        let result6 = plain.carrierAttached(Self.id, hasLeases: false)
        #expect(result6 == false, "kein offener Trageschein")
        #expect(plain.carrier == nil)

        var background = EPGBackgroundCarriage()
        background.registered(Self.id)
        _ = background.enterBackground()
        let result7 = background.carrierAttached(Self.id, hasLeases: true)
        #expect(result7 == false, "App im Hintergrund")
        var never = EPGBackgroundCarriage()
        let result8 = never.carrierAttached(Self.id, hasLeases: true)
        #expect(result8 == false, "nie angemeldet")
    }

    // MARK: - carrierEnded, leasesExhausted

    @Test func carrierEndingInForegroundEndsNothing() {
        var carriage = carried()
        let result9 = carriage.carrierEnded(Self.id)
        #expect(result9 == .none, "der Lauf geht ungetragen weiter")
        #expect(carriage.carrier == nil)
        #expect(carriage.registeredID == nil, "keine selbsttätige Neuanmeldung: die Kennung gilt nicht mehr")
    }

    @Test func backgroundAfterAForegroundExpiryEndsAll() {
        var carriage = carried()
        _ = carriage.carrierEnded(Self.id)
        let result10 = carriage.enterBackground()
        #expect(result10 == .endAll, "kein Träger mehr: wie ohne Auftrag")
    }

    @Test func theCarrierEndingInBackgroundEndsAll() {
        var carriage = carried()
        _ = carriage.enterBackground()
        let result11 = carriage.carrierEnded(Self.id)
        #expect(result11 == .endAll)
        #expect(carriage.carrier == nil)
    }

    @Test func aForeignCarrierEndingChangesNothing() {
        var carriage = carried()
        let result12 = carriage.carrierEnded("fremd")
        #expect(result12 == .none)
        #expect(carriage.carrier == Self.id)
        _ = carriage.enterBackground()
        let result13 = carriage.carrierEnded("fremd")
        #expect(result13 == .none, "auch im Hintergrund")
        #expect(carriage.carrier == Self.id)
    }

    @Test func theLastLeaseEndsTheCarrierAndInBackgroundEverything() {
        var foreground = carried()
        let result14 = foreground.leasesExhausted()
        #expect(result14 == .none, "Vordergrund: nur abschließen")
        #expect(foreground.carrier == nil)
        #expect(foreground.registeredID == nil)

        var background = carried()
        _ = background.enterBackground()
        let result15 = background.leasesExhausted()
        #expect(result15 == .endAll, "Hintergrund: sonst fröre ein Abgleich mit dem Abschluss ein (AO9-3)")
        var unattached = EPGBackgroundCarriage()
        unattached.registered(Self.id)
        let result16 = unattached.leasesExhausted()
        #expect(result16 == .none)
        #expect(unattached.registeredID == nil, "ohne Auftrag: nur die Kennung löschen")
        let result17 = unattached.carrierAttached(Self.id, hasLeases: true)
        #expect(result17 == false, "ein später Start wird abgelehnt")
    }
}

/// B-905 PR 9, Plan §26.4 „Anzeige“, G-15: Der angezeigte Anteil fällt nie.
@Suite struct EPGCarrierProgressTests {
    private let one = UUID()
    private let other = UUID()

    @Test func carrierProgressNeverRunsBackwards() {
        var progress = EPGCarrierProgress()
        var last: Int64 = 0
        for count in [0, 500, 4_000, 4_000, 100, 60_000, 12_000_000] {
            progress.apply(EPGCarriedRunEvent(runID: one, count: count, isFinished: false))
            #expect(progress.completedUnits >= last, "Stand \(count): der Anteil fällt nie")
            last = progress.completedUnits
        }
        progress.apply(EPGCarriedRunEvent(runID: one, count: 12_000_000, isFinished: true))
        #expect(progress.completedUnits >= last)
        #expect(progress.completedUnits < progress.totalUnits, "bis zum Abschluss des Auftrags bleibt der Anteil unter voll")
        #expect(progress.programmesLoaded == 12_000_000)
    }

    @Test func aStatusOfAnotherRunNeverLowersTheProgress() {
        var progress = EPGCarrierProgress()
        progress.apply(EPGCarriedRunEvent(runID: one, count: 0, isFinished: true))
        let after = progress.completedUnits
        #expect(after > 0)

        // Ein weiterer Lauf vergrößert die Gesamtmenge: der Anteil fällt nie (er steigt sogar mit dem Start des Laufs).
        progress.apply(EPGCarriedRunEvent(runID: other, count: 0, isFinished: false))
        #expect(progress.completedUnits >= after)
        // Ein verspäteter, niedrigerer Stand desselben Laufs ändert weder Anteil noch Sendungszahl.
        progress.apply(EPGCarriedRunEvent(runID: other, count: 3_000, isFinished: false))
        let high = progress.programmesLoaded
        let shown = progress.completedUnits
        progress.apply(EPGCarriedRunEvent(runID: other, count: 10, isFinished: false))
        #expect(progress.programmesLoaded == high)
        #expect(progress.completedUnits == shown)
    }

    /// Nach dem ersten fertigen Lauf fror der Anteil ein. Jetzt bewegt sich jeder Schritt jedes Laufs.
    @Test func progressKeepsMovingAcrossThreeRuns() {
        var progress = EPGCarrierProgress()
        let third = UUID()
        // Hintereinander und überlappend: Start, Zwischenstände und Ende der drei Läufe.
        func event(_ run: UUID, _ count: Int, finished: Bool = false) -> EPGCarriedRunEvent {
            EPGCarriedRunEvent(runID: run, count: count, isFinished: finished)
        }
        let steps = [
            event(one, 0), event(one, 5_000), event(other, 0), event(one, 40_000), event(other, 8_000),
            event(one, 40_000, finished: true), event(third, 0), event(other, 30_000), event(third, 6_000),
            event(other, 30_000, finished: true), event(third, 20_000), event(third, 20_000, finished: true)
        ]
        var last: Int64 = 0
        for (index, step) in steps.enumerated() {
            progress.apply(step)
            #expect(progress.completedUnits > last, "Schritt \(index): der Anteil steigt streng")
            #expect(progress.completedUnits < progress.totalUnits, "Schritt \(index): nie voll vor dem Abschluss")
            last = progress.completedUnits
        }
    }

    @Test func aRunStartsAtFiveAndAnExternalRunStaysBelowNinety() {
        var progress = EPGCarrierProgress()
        progress.apply(EPGCarriedRunEvent(runID: one, count: 0, isFinished: false))
        #expect(progress.completedUnits == 15, "5 von 100 Einheiten, gewichtet mit 0,3, auf der Skala von 1000")
        progress.apply(EPGCarriedRunEvent(runID: one, count: Int.max / 4, isFinished: false))
        #expect(progress.completedUnits < 270, "höchstens 90 von 100 Einheiten vor dem Ende des Laufs, gewichtet mit 0,3")
    }
}
