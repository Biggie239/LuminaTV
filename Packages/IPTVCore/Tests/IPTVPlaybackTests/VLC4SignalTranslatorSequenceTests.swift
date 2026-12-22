import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (A1, D0b): Die gemessenen Folgen vom Stopp bis zum Urteil. Der Übersetzer meldet
/// nur das Lauf-Ende; erst `decideRunEnd` urteilt über das Titelende.
@Suite("VLC4SignalTranslator – Messfolgen bis zum Ende-Urteil")
struct VLC4SignalTranslatorSequenceTests {
    typealias Translator = VLC4SignalTranslator

    private func stamp(_ translator: Translator) -> Translator.Stamp {
        Translator.Stamp(epoch: translator.activeEpoch, role: .active)
    }

    /// Stopp bis Urteil: Der Übersetzer meldet das Lauf-Ende, erst `decideRunEnd` urteilt.
    private func verdict(
        time: TimeInterval, position: Double, expected: TimeInterval? = nil
    ) -> (Translator.Output?, RunEndVerdict?) {
        var translator = Translator()
        translator.apply(.opened)
        _ = translator.receive(.opening, stamp: stamp(translator))
        _ = translator.receive(.playing, stamp: stamp(translator))
        translator.apply(.lifeSignObserved(stamp(translator)))
        let output = translator.receive(.stopping, stamp: stamp(translator))
        guard output == .runEnded else { return (output, nil) }
        let facts = RunEndFacts(kind: .onDemand, expectedDuration: expected, lastCredibleTime: time, lastPosition: position)
        return (output, PlaybackEndDecision.decideRunEnd(facts))
    }

    @Test("RST (9,229 s, 0,1435): Neuansatz an der gelesenen Position, kein Titelende")
    func resetMidTitle() {
        let (output, result) = verdict(time: 9.229, position: 0.1435)
        #expect(output == .runEnded)
        #expect(result == .retry(at: .fraction(0.1435)))
    }

    @Test("Verkürztes FIN (9,310 s, Position 1) ist ohne Soll-Laufzeit zunächst ein Neuansatz")
    func shortenedFin() {
        let (output, result) = verdict(time: 9.310, position: 1)
        #expect(output == .runEnded)
        #expect(result == .retry(at: .fraction(1)))
        // Mit Soll-Laufzeit hat die glaubwürdige Zeit Vorrang vor der Position 1.
        #expect(verdict(time: 9.310, position: 1, expected: 600).1 == .retry(at: .fraction(9.310 / 600)))
    }

    @Test("Vollständiger TS-Titel (15,809 s, Position 1): ohne Soll-Laufzeit Neuansatz, mit Soll-Laufzeit Ende")
    func completeTitle() {
        #expect(verdict(time: 15.809, position: 1).1 == .retry(at: .fraction(1)))
        // Die 30-s-Mindesttoleranz deckt hier den ganzen Titel; mit 600 s Soll-Laufzeit zählt es nicht.
        #expect(verdict(time: 15.809, position: 1, expected: 15.809).1 == .ended)
        #expect(verdict(time: 15.809, position: 1, expected: 600).1 == .retry(at: .fraction(15.809 / 600)))
    }

    // MARK: - Wechselfenster

    @Test("Beleg vor dem echten opening zählt nicht: Stopping UND Stopped bleiben ohne Wirkung, bis ein neuer Beleg eintrifft")
    func evidenceBeforeOpeningIsDiscarded() {
        for stop in [Translator.Event.stopping, .stopped] {
            var translator = Translator()
            translator.apply(.opened)
            translator.apply(.ownMediaChange)
            translator.apply(.lifeSignObserved(stamp(translator))) // vor dem Öffnen: verworfen
            #expect(translator.receive(stop, stamp: stamp(translator)) == nil, "vor opening \(stop)")
            #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening))
            #expect(translator.receive(stop, stamp: stamp(translator)) == nil, "nach opening \(stop)")
            translator.apply(.lifeSignObserved(stamp(translator))) // neuer Beleg danach
            #expect(translator.receive(stop, stamp: stamp(translator)) == .runEnded, "mit neuem Beleg \(stop)")
        }
    }

    @Test("Synthetisiertes Öffnen (V3.4): gilt selbst als Öffnen, bringt aber keinen Beleg mit; fremde Belege helfen nicht")
    func synthesizedOpeningNeedsFreshEvidence() {
        var translator = Translator()
        translator.apply(.opened)
        let own = stamp(translator)
        translator.apply(.openingSynthesized(own))
        // Ohne Beleg nach der Synthese: kein Lauf-Ende.
        #expect(translator.receive(.stopping, stamp: own) == nil)
        // Ein Beleg mit fremdem Stempel (alte Epoche, standby, künftig) ist ungeeignet.
        for foreign in [
            Translator.Stamp(epoch: own.epoch - 1, role: .active),
            Translator.Stamp(epoch: own.epoch, role: .standby),
            Translator.Stamp(epoch: own.epoch + 1, role: .active)
        ] {
            translator.apply(.lifeSignObserved(foreign))
            #expect(translator.receive(.stopped, stamp: own) == nil, "\(foreign)")
        }
        // Der Beleg nach der Synthese gibt frei.
        translator.apply(.lifeSignObserved(own))
        #expect(translator.receive(.stopped, stamp: own) == .runEnded)
    }

    @Test("Wechselfenster: Stopp erst nach opening UND Beleg — in jeder Reihenfolge der Voraussetzungen")
    func switchWindowNeedsOpeningAndEvidence() {
        var translator = Translator()
        translator.apply(.opened)
        translator.apply(.ownMediaChange)
        // 1) vor opening: Zustand allein reicht nicht
        #expect(translator.receive(.playing, stamp: stamp(translator)) == .raw(.playing))
        #expect(translator.receive(.paused, stamp: stamp(translator)) == .raw(.paused))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
        // 2) opening ohne Beleg
        #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening))
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
        // 3) mit Beleg
        translator.apply(.lifeSignObserved(stamp(translator)))
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == .runEnded)
    }

    @Test("Medienwechsel auf derselben Instanz: Stopping der alten Epoche fällt, das neue Medium läuft")
    func mediaChangeDropsStragglers() {
        var translator = Translator()
        translator.apply(.opened)
        _ = translator.receive(.opening, stamp: stamp(translator))
        translator.apply(.lifeSignObserved(stamp(translator)))
        let oldStamp = stamp(translator)
        translator.apply(.ownStop)
        translator.apply(.ownMediaChange)
        // Das beim Stopp eingestempelte Stopping erreicht den Hauptaktor erst jetzt.
        #expect(translator.receive(.stopping, stamp: oldStamp) == nil)
        // Ein verspäteter Beleg der alten Epoche gibt den neuen Lauf nicht frei.
        translator.apply(.lifeSignObserved(oldStamp))
        #expect(stamp(translator).epoch == oldStamp.epoch + 1)
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
        #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening))
        #expect(translator.receive(.playing, stamp: stamp(translator)) == .raw(.playing))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
        translator.apply(.lifeSignObserved(stamp(translator)))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == .runEnded)
    }
}
