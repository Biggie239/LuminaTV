import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Titel-Stern einer entfernten Fassung auf der gehosteten Filmseite** (B-908 P6-7b-1, Plan §30.q.7 GS1 bis GS13) am echten
/// Stern der Seite. Der Leser der entfernten Anker ist der echte, über `GoneReadLog` gezählt; **Ordnung nur über Halter
/// (`goneGate`), Quittungen (`goneRuns`) und Zähler**. Alle Titel und Kennungen sind erfunden.
@Suite(.serialized) @MainActor struct TitleFavoriteGoneHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func lit(_ hosted: DetailVersionHosted) async {
        await settle { hosted.probe.favoriteFrames.last?.isFavorite == true }
    }

    // MARK: - GS2, GS3: Anzeige

    @Test func gs2EineFreieFassungMitEntfernterLeuchtet() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            await lit(hosted)
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == true, "die einzige verbliebene Fassung trägt keinen Stern, der Titel schon")
            await quiet()
            #expect(hosted.probe.goneRuns == [.adopted], "ein Lauf, kein Wechsel zwischen den Sternen im Kreis")
            #expect(log.calls == 1)
            await hosted.close()
        }
    }

    @Test func gs3ZweiFassungenMitEntfernterLeuchtet() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, _, _) = try goneHost(ids: ["a", "b"], gone: ["x"], reader: reader)
            await lit(hosted)
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == true)
            await hosted.close()
        }
    }

    // MARK: - GS1: Schalter aus

    @Test func gs1SchalterAusHatDenBasisSternUndLiestNichts() async throws {
        try await withDebugGate(true) {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            await settle { hosted.probe.baseStarFrames > 0 }
            #expect(hosted.probe.baseStarFrames > 0)
            #expect(hosted.probe.favoriteFrames.isEmpty && hosted.probe.goneRuns.isEmpty && log.calls == 0)
            await hosted.close()
        }
    }

    // MARK: - GS13: ohne fremde Zeile kein Lauf

    @Test func gs13OhneFremdeZeileLaeuftKeineLesung() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: [], reader: reader)
            await settle { !hosted.probe.goneRuns.isEmpty }
            #expect(!hosted.probe.goneRuns.isEmpty && hosted.probe.goneRuns.allSatisfy { $0 == .skipped }, "Quittung „kein Lauf“")
            #expect(log.calls == 0, "Zählnaht 0")
            #expect(hosted.probe.favoriteFrames.isEmpty, "der Einzel-Fall bleibt der Basis-Stern")
            await hosted.close()
        }
    }

    // MARK: - GS6: Lesefehler

    @Test func gs6LesefehlerLaesstNurDenEigenenStand() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            log.fail(true)
            await settle { !hosted.probe.goneRuns.isEmpty }
            await quiet()
            #expect(hosted.probe.goneRuns == [.failed], "ein Lauf, Quittung „Fehler“")
            #expect(log.calls == 1)
            #expect(hosted.probe.favoriteFrames.isEmpty, "Basis-Stern, nichts Altes übernommen")
            await hosted.close()
        }
    }

    @Test func gs6bNichtLesbareZeilenBeiDerGegenpruefungSindNurDerEigeneStand() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            hosted.probe.goneFreshFetchFails = true
            await settle { !hosted.probe.goneRuns.isEmpty }
            await quiet()
            #expect(hosted.probe.goneRuns == [.failed], "Quittung „Fehler“, kein stiller Verwurf, kein Nachfolger")
            #expect(log.calls == 1)
            #expect(hosted.probe.favoriteFrames.isEmpty, "Basis-Stern: nichts übernommen, nur der eigene Stand")
            await hosted.close()
        }
    }

    // MARK: - GS7: Tipp

    @Test func gs7TippEntferntDenTitelSamtEntfernterFassung() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, container, _) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            await lit(hosted)
            favTap(hosted)
            await settle { hosted.probe.favoriteOutcomes.count >= 1 }
            #expect(hosted.probe.favoriteOutcomes == [.applied], "Absicht aus den Mitgliedern samt Menge: entfernen")
            #expect(try favRows(container).isEmpty, "auch die Zeile der entfernten Fassung ist weg")
            await settle { hosted.probe.goneRuns.contains(.skipped) }
            #expect(hosted.probe.goneRuns.contains(.skipped), "keine fremde Zeile mehr: Rückfall auf den Basis-Stern ohne Lesung")
            await hosted.close()
        }
    }

    // MARK: - GS9, GS9b: Zeilen ändern sich (zugleich der Beleg, dass die Abfrage nachzieht)

    @Test func gs9EineNeueZeileAufEntferntemAnkerStartetEinenNeuenLauf() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, container, log) = try goneHost(ids: ["a"], gone: [], reader: reader)
            await settle { !hosted.probe.goneRuns.isEmpty }
            #expect(log.calls == 0)
            let context = ModelContext(container)
            context.insert(Self.goneRow("x", source: sourceSnapshot.id))
            try context.save()
            await lit(hosted)
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == true)
            #expect(log.calls == 1 && hosted.probe.goneRuns.last == .adopted)
            await hosted.close()
        }
    }

    @Test func gs9bEineGeaenderteKennungEntziehtDieMengeSofort() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, container, _) = try goneHost(ids: ["a"], gone: ["x"], reader: reader)
            await lit(hosted)
            let before = hosted.probe.favoriteFrames.count
            let context = ModelContext(container)
            let row = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first)
            row.titleKey = "t:fremd"
            try context.save()
            await settle { hosted.probe.goneRuns.contains(.skipped) }
            let after = hosted.probe.favoriteFrames.dropFirst(before)
            #expect(after.allSatisfy { !$0.isFavorite }, "kein Bild nach der Änderung zeigt noch die alte Menge")
            #expect(hosted.probe.goneRuns.contains(.skipped), "keine fremde Zeile mehr: keine Lesung")
            await hosted.close()
        }
    }

    // MARK: - GS4, GS5: Wechsel während der angehaltenen Lesung

    enum Change: CaseIterable, CustomTestStringConvertible {
        case lockRevision, catalogEpoch
        var testDescription: String { String(describing: self) }
    }

    @Test("Wechsel bei gleichem Deck: die alte Lesung wird verworfen, ein neuer Lauf wird übernommen", arguments: Change.allCases)
    func gs4gs5WechselWaehrendDerLesungVerwirftUndStartetNeu(change: Change) async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _, log) = try goneHost(ids: ["a"], gone: ["x"], reader: reader, model: model)
            hosted.probe.goneGate.holds = true
            await settle { hosted.probe.goneGate.heldCount == 1 }
            #expect(hosted.probe.goneGate.heldCount == 1, "die erste Lesung steht am Halter")
            let baseBefore = hosted.probe.baseStarFrames
            switch change {
            case .lockRevision:
                _ = await model.setUpPINForVersionTests("1234")
                model.relock() // jetzt greift die Sperre (`.enforced`)
            case .catalogEpoch: model.noteCatalogChanged()
            }
            await settle { hosted.probe.goneGate.heldCount >= 2 }
            #expect(hosted.probe.goneGate.heldCount >= 2, "der Wechsel startet einen neuen Lauf")
            hosted.probe.goneGate.release()
            await settle { hosted.probe.goneRuns.filter { $0 == .adopted }.count == 1 && hosted.probe.goneRuns.count == log.calls }
            #expect(hosted.probe.goneRuns.filter { $0 == .adopted }.count == 1, "nur der jüngste Lauf ist übernommen")
            #expect(hosted.probe.goneRuns.filter { $0 == .discarded }.count == hosted.probe.goneRuns.count - 1, "alle älteren sind verworfen")
            if change == .lockRevision {
                // GS4: Unter Sperre zählt eine entfernte Fassung nie — der Stern leuchtet nicht, die Einzel-Fassung zeigt den Basis-Stern.
                // Der Basis-Stern steigt schon im Zwischenzustand (Deck unter neuem Stempel weg). Geprüft wird
                // deshalb erst nach einer Ruhephase NACH der letzten Übernahme: dann steht der Endzustand.
                await settle { hosted.probe.baseStarFrames > baseBefore }
                await quiet()
                #expect(hosted.probe.favoriteFrames.last?.isFavorite != true, "unter Sperre zählt eine entfernte Fassung nie")
                #expect(hosted.probe.baseStarFrames > baseBefore, "Einzel-Fassung ohne Menge: Basis-Stern")
            } else {
                await lit(hosted)
                #expect(hosted.probe.favoriteFrames.last?.isFavorite == true)
            }
            await hosted.close()
        }
    }

    // MARK: - Das Fach mit einem echten, nicht leeren Wert (M5)

    @Test func haltGibtDieEchteMengeNurBeiGanzGleichemSchluesselZurueck() async throws {
        try await withDebugGate(true) {
            let box = TitleFavoriteContainerBox()
            let container = try ModelContainerFactory.makeInMemoryContainer()
            try favSeed(box, ids: ["a"], rows: [])(container)
            let context = ModelContext(container)
            let row = Self.goneRow("x", source: sourceSnapshot.id)
            context.insert(row)
            try context.save()
            guard case .deck(let titleDeck) = favDeck(["a"], entry: "a") else { throw HoldTestError.noDeck }
            let deck = TitleFavoriteDeck.stream(titleDeck)
            let gone = try await DetailVersionReading.liveGone(container, deck, .off, true)
            #expect(!gone.isEmpty, "ein echter gelesener Wert")
            let stamp = TitleDeckStamp(entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: 0, catalogEpoch: 0)
            func key(
                run: Int = 1, revision: Int = 0, user: Bool = true, gate: Int = 0, rows: [FavoriteChannel] = [row]
            ) -> TitleFavoriteGoneKey {
                let stamp = TitleDeckStamp(entry: stamp.entry, revision: revision, catalogEpoch: 0)
                return TitleFavoriteGoneKey(
                    token: DetailVersionToken(visit: 1, run: run, stamp: stamp), deck: deck, rows: rows, userEnabled: user,
                    writeGateGeneration: gate
                )
            }
            var hold = TitleFavoriteGoneHold()
            let run = hold.begin(key())
            #expect(hold.finish(run: run, now: key(), result: gone, isCancelled: false) == .adopted)
            #expect(hold.applies(now: key(), deck: deck) == gone, "beim ganz gleichen Schlüssel gilt die Menge")
            for other in [key(run: 2), key(revision: 1), key(user: false), key(gate: 1), key(rows: [])] {
                #expect(hold.applies(now: other, deck: deck).isEmpty, "jede andere Größe entzieht die Menge")
            }
            #expect(hold.applies(now: nil, deck: deck).isEmpty)
        }
    }
}

private enum HoldTestError: Error { case noDeck }
#endif
