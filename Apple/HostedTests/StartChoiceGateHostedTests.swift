import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P5d-3a (Plan §29.29.4, SC1–SC6, N1; Öffnungskennung, Direktstart nur mit Angebot): die reine Logik der
/// drei Dialogstellen der Serienseiten.
@Suite struct StartChoiceGateHostedTests {
    private static let source = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!

    private func offer(_ episode: String = "e3", visit: Int = 1, stand: Int? = nil) -> EpisodeStartOffer {
        EpisodeStartOffer(
            episodeID: episode, visit: visit,
            stand: stand.map {
                EpisodeStandIdentity(
                    stamp: TitleEpisodeStamp(
                        deck: TitleDeckStamp(entry: .series(sourceID: Self.source, streamID: "s"), revision: 0, catalogEpoch: 0),
                        listEpoch: 0, hiddenGroups: [], loadRun: 1
                    ),
                    standRun: $0, visit: visit
                )
            }
        )
    }

    /// Öffnet und liefert die Kennung der neuen Öffnung.
    private func open(_ gate: inout StartChoiceGate, _ now: EpisodeStartOffer?) -> Int? {
        _ = gate.tap(requiresChoice: true, now: now)
        return gate.active?.id
    }

    @Test func sc1OpeningHoldsTheOfferOfNow() {
        var gate = StartChoiceGate()
        let now = offer()
        let result = gate.tap(requiresChoice: true, now: now)
        #expect(result == .showChoice)
        #expect(gate.held == now)
        #expect(gate.active?.id == 1)
    }

    @Test func sc2AnswerDeliversPolicyAndTheHeldOfferExactlyOnce() throws {
        var gate = StartChoiceGate()
        let held = offer(stand: 1)
        let id = open(&gate, held)
        let later = offer(stand: 2) // das Angebot von jetzt ist inzwischen ein anderes
        let raw = gate.answer(policy: .fromStart, opening: id, now: later)
        let answer = try #require(raw)
        #expect(answer.policy == .fromStart)
        #expect(answer.held == held, "festgehalten, nicht das von jetzt")
        #expect(answer.now == later && !answer.isCurrent)
        let second = gate.answer(policy: .fromStart, opening: id, now: later)
        #expect(second == nil, "genau einmal")
    }

    @Test func sc3ChangedOfferClosesAndDropsTheOpening() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer(stand: 1))
        let closes = gate.invalidate(opening: id, now: offer(stand: 2))
        #expect(closes, "der Dialog muss schließen")
        #expect(gate.held == nil && gate.active == nil)
        let late = gate.answer(policy: .automatic, opening: id, now: offer(stand: 2))
        #expect(late == nil)
    }

    @Test func sc3bAChangeToNothingClosesToo() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer())
        let closes = gate.invalidate(opening: id, now: nil)
        #expect(closes)
        #expect(gate.held == nil)
    }

    @Test func sc4AnswerAfterClosingDoesNothing() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer(stand: 1))
        gate.invalidate(opening: id, now: offer(stand: 2))
        let first = gate.answer(policy: .automatic, opening: id, now: offer(stand: 2))
        let second = gate.answer(policy: .fromStart, opening: id, now: offer(stand: 2))
        #expect(first == nil && second == nil)
    }

    @Test func sc5SameOfferStaysOpen() throws {
        var gate = StartChoiceGate()
        let now = offer(stand: 1)
        let id = open(&gate, now)
        let same = gate.invalidate(opening: id, now: now)
        let equal = gate.invalidate(opening: id, now: offer(stand: 1))
        #expect(!same && !equal, "gleiche Werte, gleiches Angebot")
        let raw = gate.answer(policy: .automatic, opening: id, now: now)
        let answer = try #require(raw)
        #expect(answer.isCurrent && answer.policy == .automatic)
    }

    @Test func sc6WithoutStartChoiceTheTapStartsDirectlyWhenAnOfferExists() {
        var gate = StartChoiceGate()
        let result = gate.tap(requiresChoice: false, now: offer())
        #expect(result == .start)
        #expect(gate.held == nil)
        let none = gate.answer(policy: .automatic, opening: 1, now: offer())
        #expect(none == nil)
    }

    @Test func sc6bANewTapWithoutChoiceForgetsAnOldOpening() {
        var gate = StartChoiceGate()
        _ = open(&gate, offer())
        _ = gate.tap(requiresChoice: false, now: offer())
        #expect(gate.held == nil)
    }

    @Test(arguments: [true, false])
    func sc7NothingToOfferNeitherOpensNorStartsDirectly(requiresChoice: Bool) {
        var gate = StartChoiceGate()
        let result = gate.tap(requiresChoice: requiresChoice, now: nil)
        #expect(result == .ignore, "ohne Angebot weder Direktstart noch Dialog")
        #expect(gate.held == nil)
    }

    @Test func sc7bAnOfferThatVanishesBeforeTheTapForgetsTheOldOpening() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer())
        _ = gate.tap(requiresChoice: false, now: nil)
        let late = gate.answer(policy: .automatic, opening: id, now: offer())
        #expect(late == nil)
    }

    /// N1: Wechselt nur das Ziel des Hauptknopfs (andere Folge, gleicher Besuch, keine Überlagerung), gilt die Antwort
    /// vor dem `onChange` nicht — ohne dass `invalidate` schon lief.
    @Test func sc8ATargetChangeAloneMakesTheAnswerStale() throws {
        var gate = StartChoiceGate()
        let id = open(&gate, offer("e3"))
        let raw = gate.answer(policy: .automatic, opening: id, now: offer("e1"))
        let answer = try #require(raw)
        #expect(answer.held?.episodeID == "e3" && answer.now?.episodeID == "e1")
        #expect(!answer.isCurrent)
    }

    @Test func sc9AVisitChangeAloneMakesTheAnswerStale() throws {
        var gate = StartChoiceGate()
        let id = open(&gate, offer(visit: 1))
        let raw = gate.answer(policy: .automatic, opening: id, now: offer(visit: 2))
        let answer = try #require(raw)
        #expect(!answer.isCurrent)
    }

    // MARK: - Öffnungskennung

    @Test func sc10EachOpeningGetsItsOwnIdentifier() {
        var gate = StartChoiceGate()
        let first = open(&gate, offer())
        gate.close(opening: first)
        let second = open(&gate, offer())
        #expect(first != second && first != nil && second != nil)
    }

    @Test func sc11CloseDropsTheOpeningAndTheLateAnswerStartsNothing() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer())
        gate.close(opening: id)
        #expect(gate.active == nil)
        let late = gate.answer(policy: .automatic, opening: id, now: offer())
        #expect(late == nil)
    }

    /// (b): A abgebrochen, B mit gleichem Angebot geöffnet — die alte Antwort von A verbraucht B nicht, B bleibt einmal mit
    /// der eigenen Startart beantwortbar.
    @Test func sc12AnAnswerOfAnOldOpeningNeverConsumesANewOneWithTheSameOffer() throws {
        var gate = StartChoiceGate()
        let same = offer(stand: 1)
        let idA = open(&gate, same)
        gate.close(opening: idA)
        let idB = open(&gate, same)
        #expect(idA != idB)
        let old = gate.answer(policy: .automatic, opening: idA, now: same)
        #expect(old == nil, "die alte Antwort startet nie")
        #expect(gate.active?.id == idB, "B bleibt offen")
        let raw = gate.answer(policy: .fromStart, opening: idB, now: same)
        let fresh = try #require(raw)
        #expect(fresh.policy == .fromStart && fresh.isCurrent, "B startet mit der eigenen Startart")
        let again = gate.answer(policy: .fromStart, opening: idB, now: same)
        #expect(again == nil, "genau einmal")
    }

    @Test func sc13ClosingAnOldOpeningLeavesTheNewOneAlone() {
        var gate = StartChoiceGate()
        let idA = open(&gate, offer())
        gate.close(opening: idA)
        let idB = open(&gate, offer())
        gate.close(opening: idA)
        #expect(gate.active?.id == idB)
    }

    @Test func sc14AnAnswerWithoutAnIdentifierNeverStarts() {
        var gate = StartChoiceGate()
        _ = open(&gate, offer())
        let none = gate.answer(policy: .automatic, opening: nil, now: offer())
        #expect(none == nil)
        #expect(gate.active != nil, "und verbraucht nichts")
    }

    // MARK: - Schließen und Entwertung an der Schreibstelle

    @Test func sc15CloseReportsWhetherTheOpeningWasTheActiveOne() {
        var gate = StartChoiceGate()
        let idA = open(&gate, offer())
        let first = gate.close(opening: idA)
        let again = gate.close(opening: idA)
        #expect(first && !again, "nur das erste Schließen trifft die aktive Öffnung")
        let none = gate.close(opening: nil)
        #expect(!none)
    }

    @Test func sc16AForeignCloseChangesNeitherGateNorTheAnswerability() throws {
        var gate = StartChoiceGate()
        let idA = open(&gate, offer())
        gate.close(opening: idA)
        let idB = open(&gate, offer())
        let foreign = gate.close(opening: idA)
        #expect(!foreign, "die Darstellung von B darf nicht geschlossen werden")
        let raw = gate.answer(policy: .automatic, opening: idB, now: offer())
        #expect(try #require(raw).isCurrent, "B bleibt beantwortbar")
    }

    @Test func sc17AnOutdatedInvalidationOfAnOldOpeningLeavesTheNewOneAlone() {
        var gate = StartChoiceGate()
        let idA = open(&gate, offer(stand: 1))
        gate.close(opening: idA)
        let idB = open(&gate, offer(stand: 2))
        let outdated = gate.invalidate(opening: idA, now: nil)
        #expect(!outdated && gate.active?.id == idB)
    }

    @Test func sc18InvalidationComparesAgainstTheLiveOfferOfTheGivenOpening() {
        var gate = StartChoiceGate()
        let id = open(&gate, offer(stand: 1))
        let unchanged = gate.invalidate(opening: id, now: offer(stand: 1))
        #expect(!unchanged && gate.active?.id == id)
        let changed = gate.invalidate(opening: id, now: offer(stand: 2))
        #expect(changed && gate.active == nil)
    }
}
#endif
