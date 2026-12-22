import Foundation
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 G2 (Plan §30.r.5, §30.r.11 ÜV1, ÜV2, ÜV3, ÜV4/4b, ÜV5, ÜV7, ÜV8): der Übernahmevertrag als reine Wertrechnung, ohne Fenster.
/// Der Schlüssel eines Laufs ist hier eine Zahl; jede Aussage hängt an der festen Reihenfolge der Prüfungen, nie an Fristen.
@MainActor
@Suite struct TitleFavoriteSettleTests {
    private struct Failure: Error {}

    private let sourceID = UUID()
    private let open = ContentLockEpoch.off
    private let lockedA = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
    private let lockedB = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 1)

    /// Eine Lesung: gebündelt mit Marke `mark` oder ungebündelt (`stand == nil`).
    private func reading(
        bundled: Bool = true, mark: Set<HiddenGroupKey> = [], gone: TitleFavoriteGroupReading.Gone = .included
    ) -> TitleFavoriteGroupReading {
        let star = TitleStarMode(mode: TitleListMode(isGrouping: bundled, gate: TitleListMode.current.gate), writeGate: TitleGroupingReleaseGate.snapshot)
        let generation = UUID()
        return TitleFavoriteGroupReading(
            star: star,
            stand: bundled ? TitleFavoriteStand(sourceID: sourceID, kind: .vod, generation: generation, hiddenMark: mark) : nil,
            listing: bundled
                ? .bundled(entries: [], channels: [], series: [], generation: generation, hiddenMark: mark)
                : .unbundled(rows: [], channels: [], series: []),
            rowIdentities: [:], representatives: [:], titles: [], cardIdentities: nil, gone: bundled ? gone : .notRead
        )
    }

    private func group(_ name: String) -> HiddenGroupKey { HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: name) }

    /// Die Größen von jetzt: Schlüssel, Epoche und Marke je Aufruf (die Werte sind Konstanten des Tests).
    private func now(key: Int = 1, epoch: ContentLockEpoch? = nil, mark: Set<HiddenGroupKey>? = []) -> TitleFavoriteSettle.Now<Int> {
        TitleFavoriteSettle.Now(key: { key }, lockEpoch: { epoch ?? open }, mark: { mark })
    }

    private func settle(
        _ result: Result<TitleFavoriteGroupReading, any Error>, runKey: Int = 1, runEpoch: ContentLockEpoch? = nil, fach: Int = 0,
        now: TitleFavoriteSettle.Now<Int>, retry: inout TitleFavoriteRetry<Int>
    ) -> TitleFavoriteSettle.Outcome<Bool> {
        TitleFavoriteSettle.settle(
            result, runKey: runKey, runEpoch: runEpoch ?? open, fach: fach, now: now, retry: &retry, map: { $0.stand != nil }
        )
    }

    // MARK: ÜV1

    /// ÜV1: A wartet, B übernimmt, A wirft: Der späte Fehler des ersetzten Laufs ist wirkungslos, **kein** Nachfolger (kein `.needsBase`,
    /// kein `.retry`). Auch eine späte Lesung des ersetzten Laufs setzt nichts. Rot: die Schlüsselprüfung hinter den Fehlerzweig setzen.
    @Test func uv1ALateFailureOfAReplacedRunSetsNothing() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.failure(Failure()), runKey: 1, now: now(key: 2), retry: &retry) == .discard(.replaced))
        #expect(settle(.success(reading()), runKey: 1, now: now(key: 2), retry: &retry) == .discard(.replaced))
        #expect(settle(.success(reading(mark: [group("x")])), runKey: 1, now: now(key: 2, mark: []), retry: &retry) == .discard(.replaced),
                "auch eine abweichende Marke eines ersetzten Laufs gibt keine Wiederholung")
        // Die Wiederholung wurde dabei nicht verbraucht.
        #expect(settle(.success(reading(mark: [group("x")])), now: now(mark: []), retry: &retry) == .retry)
    }

    // MARK: ÜV2

    /// ÜV2: Der Fehler des aktuellen Laufs führt zur Basislesung (Einzelkarten, E47), nicht zu einem leeren Ergebnis; ein zweiter Fehler
    /// im Rückfall ist `.baseFailed` (ÜV2b) und gibt keinen Nachfolger.
    @Test func uv2ACurrentFailureNeedsTheBaseAndASecondOneIsBaseFailed() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.failure(Failure()), now: now(), retry: &retry) == .needsBase)
        let second = TitleFavoriteSettle.settleBase(.failure(Failure()), runKey: 1, runEpoch: open, now: now(), map: { _ in true })
        #expect(second == .discard(.baseFailed))
        let adopted = TitleFavoriteSettle.settleBase(.success(reading(bundled: false)), runKey: 1, runEpoch: open, now: now(), map: { _ in true })
        #expect(adopted == .adopt(true))
    }

    /// Die Marke ist nicht lesbar: Basislesung, nie „leere Menge“.
    @Test func anUnreadableMarkNeedsTheBase() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.success(reading(mark: [])), now: now(mark: nil), retry: &retry) == .needsBase)
    }

    /// Eine ungebündelte Lesung (`stand == nil`) ist gültig und braucht keine Marke; ein Gruppenfehler ist der gültige eigene Stand (E46).
    @Test func anUnbundledReadingAndAGroupFailureAreAdopted() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.success(reading(bundled: false)), now: now(mark: nil), retry: &retry) == .adopt(false))
        #expect(settle(.success(reading(gone: .failed(.read))), now: now(), retry: &retry) == .adopt(true))
    }

    // MARK: ÜV3

    /// ÜV3: Abbruch zuerst, vor Sperre, Schlüssel und Fehler; ein `CancellationError` der Lesung ist ein Abbruch, nie ein Fehler.
    /// Rot: die Abbruchprüfung aus `gates` entfernen (der Lauf mit Fehler endet dann in `.needsBase`).
    @Test func uv3CancellationSetsNothingAtAnyStep() async {
        let task = Task { @MainActor () -> [TitleFavoriteSettle.Outcome<Bool>] in
            while !Task.isCancelled { await Task.yield() }
            var retry = TitleFavoriteRetry<Int>()
            return [
                settle(.success(reading()), now: now(), retry: &retry),
                settle(.failure(Failure()), runEpoch: lockedA, now: now(key: 2, epoch: lockedB), retry: &retry),
                TitleFavoriteSettle.settleBase(.success(reading(bundled: false)), runKey: 1, runEpoch: open, now: now(), map: { _ in true })
            ]
        }
        task.cancel()
        let outcomes = await task.value
        #expect(outcomes == [.discard(.cancelled), .discard(.cancelled), .discard(.cancelled)])
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.failure(CancellationError()), now: now(), retry: &retry) == .discard(.cancelled))
        let base = TitleFavoriteSettle.settleBase(.failure(CancellationError()), runKey: 1, runEpoch: open, now: now(), map: { _ in true })
        #expect(base == .discard(.cancelled))
    }

    // MARK: ÜV4

    /// ÜV4: Weicht die Marke ab, gibt es genau **eine** Wiederholung; ÜV4b: bei gleichem fachlichem Schlüssel danach die Basis, auch wenn der
    /// Ladezähler (er steht im Schlüssel des Laufs, nicht im fachlichen) gestiegen ist. Ein neuer fachlicher Schlüssel erlaubt wieder eine.
    /// Rot: `TitleFavoriteRetry.allow` immer `true` (ÜV4b: dann nie die Basis).
    @Test func uv4ADeviatingMarkRetriesExactlyOncePerSubject() {
        var retry = TitleFavoriteRetry<Int>()
        let deviating = reading(mark: [group("a")])
        #expect(settle(.success(deviating), fach: 7, now: now(mark: []), retry: &retry) == .retry)
        // Der Folgelauf trägt einen höheren Ladezähler (anderer Schlüssel des Laufs), aber dieselbe fachliche Größe.
        #expect(settle(.success(deviating), runKey: 2, fach: 7, now: now(key: 2, mark: []), retry: &retry) == .needsBase)
        #expect(settle(.success(deviating), runKey: 3, fach: 7, now: now(key: 3, mark: []), retry: &retry) == .needsBase)
        // Ein echter Auslöser (anderer fachlicher Schlüssel) erlaubt wieder genau eine.
        #expect(settle(.success(deviating), runKey: 4, fach: 8, now: now(key: 4, mark: []), retry: &retry) == .retry)
    }

    /// ÜV4c: Ein zwischenzeitlicher Auftrag setzt die Wiederholungsgrenze zurück. A verbraucht die Wiederholung, B wird
    /// **ohne** Wiederholung (passende Marke) von einem aktuellen Lauf übernommen, zurück bei A bekommt A wieder genau eine. Ein ersetzter
    /// Lauf (er erreicht `observe` nie) setzt nichts zurück. Rot: `observe` aus `settle` entfernen.
    @Test func uv4cAnInterveningSubjectResetsTheRetryBoundary() {
        var retry = TitleFavoriteRetry<Int>()
        let deviating = reading(mark: [group("a")])
        #expect(settle(.success(deviating), fach: 1, now: now(mark: []), retry: &retry) == .retry)
        #expect(settle(.success(deviating), fach: 1, now: now(mark: []), retry: &retry) == .needsBase)
        // Ein ersetzter Lauf eines anderen Auftrags beobachtet nichts: A bleibt verbraucht.
        #expect(settle(.success(reading()), runKey: 9, fach: 2, now: now(key: 8), retry: &retry) == .discard(.replaced))
        #expect(settle(.success(deviating), fach: 1, now: now(mark: []), retry: &retry) == .needsBase)
        // B wird von einem aktuellen Lauf übernommen (Marke passt, keine Wiederholung nötig).
        #expect(settle(.success(reading()), fach: 2, now: now(mark: []), retry: &retry) == .adopt(true))
        #expect(settle(.success(deviating), fach: 1, now: now(mark: []), retry: &retry) == .retry, "zurück bei A: wieder genau eine")
        #expect(settle(.success(deviating), fach: 1, now: now(mark: []), retry: &retry) == .needsBase)
    }

    /// Weg 4: Der beobachtete Austritt aus der Betriebsart (`noteGroupingMode(false)`) setzt den Wiederholungszustand des
    /// Tabs sofort zurück, **ohne** dass eine Einzelkartenlesung endet; ein Zurückschreiben des Basisweges (`adoptBase`) fasst ihn nicht an, und
    /// `clear()` (Sperrwechsel) auch nicht. Rot: die Rücksetzung in `noteGroupingMode` entfernen (bzw. in `adoptBase` einbauen: dann ist die
    /// letzte Aussage rot).
    @Test func leavingTheGroupingModeResetsTheRetryBoundaryWithoutAReadingEnding() {
        let basis = TitleFavoriteBasis(
            sourceID: sourceID, kind: .vod, trigger: nil, writeGate: TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
        )
        let subject = FavoritesRunSubject(basis: basis, favorites: [], hiddenTick: 0, sourceIDs: [sourceID])
        var list = FavoritesTitleList()
        let first = list.retry.allow(subject)
        let second = list.retry.allow(subject)
        #expect(first && !second, "einmal verbraucht")
        list.noteGroupingMode(true)
        let stillInMode = list.retry.allow(subject)
        #expect(!stillInMode, "in der Betriebsart bleibt die Grenze")
        list.noteGroupingMode(false)
        let afterExit = list.retry.allow(subject)
        #expect(afterExit, "beobachteter Austritt: neuer Auftrag, wieder genau eine Wiederholung, ohne dass eine Lesung endet")
        list.adoptBase() // ein später Rücklauf des Basisweges
        list.clear() // Leeren bei Sperrwechsel ist kein fachlicher Wechsel
        let afterLateBase = list.retry.allow(subject)
        #expect(!afterLateBase, "ein später Rücklauf des Basisweges verändert die Grenze des neuen Auftrags nicht")
    }

    /// Der Abdruck einer Favoritenzeile (F-9) ändert sich mit jedem seiner Felder, auch bei gleicher ID. Rot: ein Feld aus dem Abdruck nehmen.
    @Test func theRowSignatureChangesWithEveryFieldOfTheRow() {
        let source = UUID()
        func row() -> FavoriteChannel {
            let row = FavoriteChannel(channelStreamID: "a", sourceID: source, kind: .series)
            row.seriesKey = "k"
            row.seriesGroupTitle = "G"
            row.titleKey = "t:1"
            row.addedAt = Date(timeIntervalSince1970: 100)
            return row
        }
        let base = row()
        let reference = FavoriteRowSignature(base)
        func changed(_ edit: (FavoriteChannel) -> Void) -> Bool {
            let copy = row()
            copy.id = base.id
            edit(copy)
            return FavoriteRowSignature(copy) != reference
        }
        #expect(!changed { _ in }, "gleiche Werte, gleicher Abdruck")
        #expect(changed { $0.channelStreamID = "b" })
        #expect(changed { $0.seriesKey = "k2" })
        #expect(changed { $0.seriesGroupTitle = "H" })
        #expect(changed { $0.titleKey = "t:2" })
        #expect(changed { $0.addedAt = Date(timeIntervalSince1970: 200) })
        #expect(FavoriteRowSignature.signatures(of: [base, row()]).count == 2)
    }

    /// Passt die Marke, wird übernommen, ohne die Wiederholung zu verbrauchen.
    @Test func aMatchingMarkIsAdoptedWithoutUsingTheRetry() {
        var retry = TitleFavoriteRetry<Int>()
        let mark: Set<HiddenGroupKey> = [group("a")]
        #expect(settle(.success(reading(mark: mark)), fach: 7, now: now(mark: mark), retry: &retry) == .adopt(true))
        #expect(settle(.success(reading(mark: mark)), fach: 7, now: now(mark: []), retry: &retry) == .retry)
    }

    // MARK: ÜV5, ÜV8

    /// ÜV5: Wechselt der Schlüssel und der Neulauf ist angehalten, ist der gezeigte Wert nicht lesbar. Rot: den Schlüsselvergleich in
    /// `value(under:lockEpoch:)` entfernen.
    @Test func uv5AChangedKeyMakesTheValueUnreadable() {
        let held = TitleFavoriteHeld(key: 1, builtFor: open, value: "Karten")
        #expect(held.value(under: 1, lockEpoch: open) == "Karten")
        #expect(held.value(under: 2, lockEpoch: open) == nil)
    }

    /// ÜV8: Sperren **nach** der Übernahme: Der Wert ist ohne Neulesung nicht mehr lesbar, auch bei gleichem Schlüssel; eine offene Epoche
    /// zeigt weiter. Rot: die Epochenprüfung aus `value(under:lockEpoch:)` entfernen.
    @Test func uv8LockingAfterAdoptionHidesTheValueWithoutARead() {
        let held = TitleFavoriteHeld(key: 1, builtFor: lockedA, value: "Karten")
        #expect(held.value(under: 1, lockEpoch: lockedA) == "Karten")
        #expect(held.value(under: 1, lockEpoch: lockedB) == nil, "ein Katalogwechsel unter Sperre")
        let openHeld = TitleFavoriteHeld(key: 1, builtFor: open, value: "Karten")
        #expect(openHeld.value(under: 1, lockEpoch: open) == "Karten")
        #expect(openHeld.value(under: 1, lockEpoch: lockedA) == nil, "erneutes Sperren")
    }

    // MARK: ÜV7

    /// ÜV7 (je eigener Lauf): Greift die Sperre während der Lesung, ist der Lauf verworfen (`.lock`) — **vor** dem Schlüsselvergleich
    /// (auch bei gleichem Schlüssel) und für Erfolg wie Fehler. Rot: den `permitsData`-Schritt aus `gates` entfernen.
    @Test func uv7AFreshLockDiscardsTheRunEvenWithTheSameKey() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.success(reading()), now: now(epoch: lockedA), retry: &retry) == .discard(.lock))
        #expect(settle(.failure(Failure()), now: now(epoch: lockedA), retry: &retry) == .discard(.lock))
        #expect(settle(.success(reading()), runKey: 1, now: now(key: 2, epoch: lockedA), retry: &retry) == .discard(.lock),
                "die Sperre geht dem Schlüssel vor")
    }

    /// ÜV7b: Greift die Sperre während des Basis-Rückfalls, ist auch er verworfen. Rot: den Schritt aus `gates` entfernen.
    @Test func uv7bALockDuringTheFallbackDiscardsIt() {
        let result = TitleFavoriteSettle.settleBase(
            .success(reading(bundled: false)), runKey: 1, runEpoch: open, now: now(epoch: lockedA), map: { _ in true }
        )
        #expect(result == .discard(.lock))
        let failed = TitleFavoriteSettle.settleBase(.failure(Failure()), runKey: 1, runEpoch: open, now: now(epoch: lockedA), map: { _ in true })
        #expect(failed == .discard(.lock), "ein Lesefehler unter neuer Sperre ist keine Basis-Panne")
    }

    /// ÜV7c: Sperre A→B→A: Die Epoche ist wieder A (die Prüfung lässt sie zu), der Sperrzähler im Schlüssel des Laufs ist aber ein anderer:
    /// verworfen als ersetzt. Der Nachfolger kommt aus dem Ladeschlüssel (Sperrzähler), nie aus dem Ladezähler.
    @Test func uv7cALockRoundTripIsCaughtByTheKey() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.success(reading()), runKey: 1, runEpoch: lockedA, now: now(key: 2, epoch: lockedA), retry: &retry) == .discard(.replaced))
    }

    /// ÜV7d: Bei abgeschalteter Gruppierung (kein Auslöser in der Basis) trägt allein die Epoche: Ein Katalogwechsel unter Sperre
    /// verwirft den Lauf, obwohl der Schlüssel gleich ist.
    @Test func uv7dWithoutGroupingTheEpochAloneDiscards() {
        var retry = TitleFavoriteRetry<Int>()
        #expect(settle(.success(reading(bundled: false)), runEpoch: lockedA, now: now(epoch: lockedB), retry: &retry) == .discard(.lock))
    }

    // MARK: Basis

    /// Ohne Auslöser ist die Betriebsart die Basis (nichts gebündelt, kein Gone); mit Auslöser folgen Bündelung und Gone dem Schreib-Tor.
    @Test func theBasisDerivesTheStarModeInOnePlace() {
        let closed = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
        let opened = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 0)
        let none = TitleFavoriteBasis(sourceID: sourceID, kind: .vod, trigger: nil, writeGate: opened)
        #expect(!none.star.bundles && !none.star.titleWide, "ohne Betriebsart nie Gone, auch bei offenem Schreib-Tor")
        let mode = TitleListMode(isGrouping: true, gate: TitleListMode.current.gate)
        let trigger = TitleListTrigger(mode: mode, lockRevision: 0, catalogEpoch: 0, catalogGeneration: 0)
        #expect(TitleFavoriteBasis(sourceID: sourceID, kind: .vod, trigger: trigger, writeGate: closed).star.titleWide == false)
        #expect(TitleFavoriteBasis(sourceID: sourceID, kind: .vod, trigger: trigger, writeGate: opened).star.titleWide)
        // Die Generation des Schreib-Tors gehört zur Basis: gleicher Öffnungsstand, andere Generation ist eine andere Basis.
        let later = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 1)
        #expect(TitleFavoriteBasis(sourceID: sourceID, kind: .vod, trigger: trigger, writeGate: closed)
            != TitleFavoriteBasis(sourceID: sourceID, kind: .vod, trigger: trigger, writeGate: later))
    }
}
