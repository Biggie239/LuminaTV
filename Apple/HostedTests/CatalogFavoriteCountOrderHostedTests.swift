import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-7c-2a: Zahl der Zeile „Favoriten“, Teil 2 (Fehlerklasse: eine Zahl gilt nur für den aktuellen Auftrag).
@MainActor
@Suite(.serialized) struct CatalogFavoriteCountOrderHostedTests {
    // MARK: Anzeige und Auftrag (Fehlerklasse: eine Zahl gilt nur für den aktuellen Auftrag)

    /// Weg „gleiche ID“: Ändert sich eine Favoritenzeile mit gleicher ID (hier ihre Titelkennung: von `t:1` auf eine Kennung ohne freie
    /// Fassung), liest die Zeile neu, und die Zahl folgt (1 → 0). Rot: `favorites` (Abdrücke) aus dem Ladeschlüssel durch die IDs ersetzen.
    @Test func aChangedFavoriteRowWithTheSameIDStartsANewRun() async throws {
        let bed = try await Bed(writeGate: true, stars: ["x"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        let row = try #require(try bed.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>()).first)
        row.titleKey = "t:9"
        try bed.container.mainContext.save()
        await bed.waitOutcomes(2)
        await bed.waitShown(0)
        #expect(bed.outcomes.last == .adopted(0))
    }

    /// Weg „Katalogwechsel“ (GZ3): Ein reiner Katalog-Commit (Katalogzähler) startet einen neuen Lauf. Rot: `titleListTrigger` aus dem Ladeschlüssel.
    @Test func gz3ACatalogChangeAloneStartsANewRun() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a"])
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        let starts = bed.started
        bed.parental.noteCatalogChanged()
        await bed.wait { bed.started > starts }
        await bed.waitOutcomes(2)
        #expect(bed.outcomes.last == .adopted(1))
    }

    /// Weg „endgültiger Lesefehler“: Wird der letzte Stern entfernt und scheitern danach Titel- **und** Basislesung, bleibt nicht die alte Zahl
    /// stehen: Die Zeile zeigt nichts (leerer Basiszustand), und es gibt keinen Nachfolger. Rot: `keepCountAfterFailure` durch `break` ersetzen.
    @Test func aFinalReadFailureNeverKeepsTheNumberOfADifferentFavoriteSet() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        bed.failures = 2
        let context = bed.container.mainContext
        for row in try context.fetch(FetchDescriptor<FavoriteChannel>()) { context.delete(row) }
        try context.save()
        await bed.waitOutcomes(2)
        #expect(bed.outcomes.last == .discarded(.baseFailed))
        await bed.waitShown(nil)
        #expect(bed.shown.last == .some(nil), "keine veraltete 1")
    }

    /// Weg „Rückfall verspätet“: Ändert sich der Auftrag **während des Rückfalls**, wird die Basiszahl nicht übernommen (nie die 2 aus dem
    /// ersetzten Lauf); der Nachfolger zählt. Rot: `settleBase` ohne Schlüsselprüfung (`gates` ohne Schritt 3).
    @Test func aLateFallbackOfAReplacedRunIsDiscarded() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        bed.failures = 1
        bed.afterFallback = { bed.poke() }
        bed.poke()
        await bed.waitOutcomes(3)
        #expect(!bed.outcomes.contains(.fallback(2)), "die Basiszahl des ersetzten Laufs wurde nicht übernommen")
        await bed.waitShown(1)
        #expect(!bed.shown.dropFirst(2).contains(2))
    }

    /// VZ2: Scheitert die Titel-Lesung des aktuellen Laufs, zählt die **Basiszählung** (zwei Zeilen), nicht 0 und nicht ein Abbruch.
    /// Rot: den Rückfall bei `.needsBase` weglassen (`.unchanged` statt `resolveBase`).
    @Test func vz2AReadFailureFallsBackToTheBaseCount() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"])
        defer { bed.tearDown() }
        bed.failures = 1
        await bed.waitOutcomes(1)
        #expect(bed.outcomes == [.fallback(2)])
        await bed.waitShown(2)
    }

    /// VZ2b: Ein Katalogwechsel bei **unveränderten Favoritenzeilen** und zwei Lesefehlern lässt die alte Zahl nicht stehen: Der Auslöser (Katalogzähler
    /// und -generation) gehört zum Auftrag der gehaltenen Zahl. Es gibt keinen Nachfolger. Rot: in `keepCountAfterFailure` nur den Scope ohne Basis vergleichen.
    @Test func vz2bACatalogChangeWithTwoReadFailuresDoesNotKeepTheOldNumber() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        bed.failures = 2
        bed.parental.noteCatalogChanged()
        await bed.waitOutcomes(2)
        #expect(bed.outcomes.last == .discarded(.baseFailed))
        await bed.waitShown(nil)
        let starts = bed.started
        await bed.redraw()
        #expect(bed.started == starts && bed.shown.last == .some(nil), "keine veraltete 1, kein Nachfolger")
    }

    /// VZ2c: Der Katalogwechsel ändert die Sollzahl (die letzte freie Fassung des Titels fällt weg): Der Neulauf zählt 0; die alte 1 steht höchstens bis dahin.
    @Test func vz2cACatalogChangeThatChangesTheTargetCountIsFollowedByANewRun() async throws {
        let bed = try await Bed(writeGate: true, stars: ["x"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        let context = bed.container.mainContext
        // Wie beim Import auf einen leeren Bestand wechseln. Die alte Generation bleibt
        // für noch laufende Leser erhalten, bis sie ihren Zugriff beendet haben.
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        let before = bed.outcomes.count
        meta.setActiveChannelGeneration(UUID(), for: .vod)
        try context.save()
        bed.parental.noteCatalogChanged()
        await bed.wait { bed.outcomes.dropFirst(before).contains(.adopted(0)) }
        await bed.waitShown(0)
        #expect(bed.outcomes.last == .adopted(0))
    }

    // MARK: Auftragszugehörigkeit, Jugendschutz, Wiederholung

    /// Kippt das Schreib-Tor **während des Laufs**, wird die alte Antwort nicht übernommen (`.replaced`); der Nachfolger kommt aus dem
    /// Schlüssel (Wecker) und zählt unter dem neuen Tor. Rot: das Schreib-Tor aus dem Ladeschlüssel nehmen.
    @Test func aWriteGateChangeDuringTheRunDiscardsItAndTheKeyStartsTheSuccessor() async throws {
        let bed = try await Bed(writeGate: false, stars: ["x"])
        defer { bed.tearDown() }
        bed.afterRead = {
            bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 1)
        }
        await bed.waitOutcomes(1)
        #expect(bed.outcomes.first == .discarded(.replaced) || bed.outcomes.first == .discarded(.cancelled))
        TitleGroupingReleaseGate.setDebugWriteOverride(TitleGroupingReleaseGate.debugWriteRawValue)
        await bed.waitShown(1)
        #expect(!bed.shown.contains(0), "es gab keine Zwischenzahl aus dem verworfenen Lauf")
    }

    /// VZ3/ÜV7: Sperrt der Nutzer **während** der Lesung, wird die Lesung unter der alten Sperre nicht übernommen (die Zahl 1 erscheint nie
    /// nach dem Sperren); der Nachfolger zählt unter der Sperre (keine entfernte Fassung, gesperrte Gruppe: 0). Kein Einzel-Rot-Beleg: Abbruch
    /// und Schlüssel fangen den Lauf ebenfalls; der `permitsData`-Schritt von `settle` hat seinen eigenen in `TitleFavoriteSettleTests`.
    @Test func vz3ALockDuringTheReadingNeverShowsTheOldCount() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b", "x"], pin: true)
        defer { bed.tearDown() }
        await bed.waitShown(1)
        bed.afterRead = { try? await bed.lockGroup() }
        bed.poke()
        await bed.waitOutcomes(2)
        let afterLock = bed.shown.count
        #expect(bed.outcomes.contains { if case .discarded = $0 { true } else { false } })
        await bed.waitShown(0)
        #expect(!bed.shown[afterLock...].contains(1), "nach dem Sperren nie die Zahl unter der alten Sperre")
    }

    /// VZ3 (Wert): Sperrt sich die Epoche nach der Übernahme, ist die Zahl unsichtbar, ohne Neulesung; ein anderer Schlüssel ebenso.
    /// Rot: `permitsData` aus `TitleFavoriteHeld.value` entfernen.
    @Test func vz3AHeldCountBecomesInvisibleUnderALockOrAnotherKey() {
        let open = ContentLockEpoch.off
        let locked = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
        let key = CatalogCountKey(sourceID: UUID(), kind: .vod, star: nil)
        let scope = CatalogCountScope(
            sourceIDs: [], importPresented: false, favorites: [], hiddenGroupIDs: [], favoriteGroupIDs: [], healRevision: 0, hiddenTick: 0
        )
        let subject = CatalogCountSubject(
            basis: TitleFavoriteBasis(sourceID: UUID(), kind: .vod, trigger: nil, writeGate: .init(isOpen: false, generation: 0)), scope: scope
        )
        var state = CatalogCountState()
        state.adopt(3, key: key, epoch: open, subject: subject)
        #expect(state.shown(under: key, lockEpoch: open) == 3 && state.isComputed(for: subject))
        #expect(state.shown(under: key, lockEpoch: locked) == nil)
        #expect(state.shown(under: CatalogCountKey(sourceID: key.sourceID, kind: .series, star: nil), lockEpoch: open) == nil)
        let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
        let bundled = TitleStarMode(mode: mode, writeGate: .init(isOpen: true, generation: 0))
        state.adopt(5, key: CatalogCountKey(sourceID: key.sourceID, kind: .vod, star: bundled), epoch: open, subject: subject)
        #expect(state.shown(under: key, lockEpoch: open) == nil, "die Zahl der Betriebsart ersetzt die Basiszählung")
    }

    /// Weicht die Marke **dauerhaft** ab (jede frische Marke ist eine andere), gibt es genau **eine** Wiederholung, danach die Basis; der
    /// Ladezähler setzt die Grenze nicht zurück. Rot: `TitleFavoriteRetry` am Ladezähler (`countRetryCount`) statt am fachlichen Auftrag.
    @Test func aPermanentlyDeviatingMarkRetriesOnceAndThenFallsBack() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"])
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        var reads = 0
        bed.markRead = { [sourceID = bed.sourceID] _, _ in
            reads += 1
            return [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Dauerhaft \(reads)")]
        }
        bed.poke()
        await bed.waitOutcomes(3)
        #expect(bed.outcomes[1] == .discarded(.retry), "genau eine Wiederholung")
        #expect(bed.outcomes[2] == .fallback(2), "danach die Basis, kein zweiter Wiederholungslauf")
        #expect(bed.requests.filter { !$0.star.bundles }.count == 1)
    }
}
#endif
