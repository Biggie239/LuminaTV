import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Staffelwahl, Übernahme (Herkunft & Pin-Erfassung), Leser-Marke und Abruffehler der Xtream-Seite** (B-908 P5d-4,
/// Plan §29.29.4, §29.30 N2): ES-S1–ES-S4, ES-C1–ES-C12, ES-L1–ES-L2, ES-F1–ES-F3.
@Suite(.serialized)
@MainActor
struct SeriesStandSeasonCarryHostedTests: SeriesStandWorld {
    let sourceSnapshot = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Prüf-Xtream", credentialRef: nil, createdAt: Date())

    // MARK: Staffelwahl (E14, ES-S1 bis ES-S4)

    @Test func esS1AutomatischeStartstaffelFaelltImSelbenZeichnenAufDieEigeneZurueck() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(season: 2, number: 1, position: 600, finished: false)],
                seasons: [1: 2, 2: 2], model: model
            )
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
            await lockGroup(model, "b")
            await settleLong { page(rig.hosted)?.selectedSeason == "Staffel 1" }
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 1")
        }
    }

    @Test func esS2SelbstAngetippteStaffelBleibtNachDerSperre() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(season: 2, number: 1, position: 600, finished: false)],
                seasons: [1: 2, 2: 2], model: model
            )
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
            rig.probe.selectSeason?("Staffel 2")
            let readsBefore = rig.recorder.reads
            await lockGroup(model, "b")
            await settleLong { rig.recorder.reads > readsBefore && rig.recorder.finishes >= 2 }
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
        }
    }

    @Test func esS3GueltigkeitKehrtZurueckUndDieTitelStaffelStehtWieder() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(season: 2, number: 1, position: 600, finished: false)],
                seasons: [1: 2, 2: 2]
            )
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
            try hideGroup(rig, "b", hidden: true)
            await settleLong { page(rig.hosted)?.selectedSeason == "Staffel 1" }
            try hideGroup(rig, "b", hidden: false)
            await settleLong { page(rig.hosted)?.selectedSeason == "Staffel 2" }
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
        }
    }

    @Test func esS4VorauswahlBestimmtDieStaffelWieHeuteAuchBeiFremdstandInStaffel2() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(season: 2, number: 1, position: 600, finished: false)],
                seasons: [1: 2, 2: 2], preferred: episodeStreamID("a", 1, 2)
            )
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 1")
            #expect(button(rig) == episodeStreamID("a", 1, 2))
        }
    }

    // MARK: Übernahme und Herkunft (F3, N2, ES-C1 bis ES-C12)

    @Test func esC1FremdesZielWandertNurAlsPinUndNachDerSperreGiltDerEigeneRueckfall() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(version: "c", number: 3, position: 600, finished: false)],
                versions: ["a", "b", "c"], model: model
            )
            #expect(button(rig) == episodeStreamID("a", 1, 3))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("b", 1, 3))
            let readsBefore = rig.recorder.reads
            await lockGroup(model, "c")
            await settleLong { rig.recorder.reads > readsBefore && button(rig) == episodeStreamID("b", 1, 1) }
            #expect(button(rig) == episodeStreamID("b", 1, 1))
            rig.probe.playButton?()
            #expect(rig.probe.opened.last?.streamID == episodeStreamID("b", 1, 1))
        }
    }

    @Test func esC2UebernahmeEigenerHerkunftWieHeute() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(version: "a", number: 2, position: 600, finished: false)],
                versions: ["a", "b"], model: model
            )
            #expect(button(rig) == episodeStreamID("a", 1, 2))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("b", 1, 2))
        }
    }

    @Test func esC3StaffelAusTitelstandWirdNichtFestUebernommen() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(version: "c", season: 2, number: 1, position: 600, finished: false)],
                versions: ["a", "b", "c"], seasons: [1: 2, 2: 2], model: model
            )
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            await lockGroup(model, "c")
            await settleLong { page(rig.hosted)?.selectedSeason == "Staffel 1" }
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 1")
        }
    }

    @Test func esC4AueberBNachCUeberDieNormaleWahlMitEntwertungAufC() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(version: "d", number: 3, position: 600, finished: false)],
                versions: ["a", "b", "c", "d"], model: model
            )
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("b", 1, 3))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "c")()
            await settleLong { shownSeries(rig.hosted) == "c" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("c", 1, 3))
            await lockGroup(model, "d")
            await settleLong { button(rig) == episodeStreamID("c", 1, 1) }
            #expect(button(rig) == episodeStreamID("c", 1, 1))
        }
    }

    @Test func esC5AueberBNachCUeberAndereFassungNachGescheitertemStartMitEntwertungAufC() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(version: "d", number: 3, position: 600, finished: false)],
                versions: ["a", "b", "c", "d"], model: model
            )
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 3), target: "b")
            #expect(button(rig) == episodeStreamID("b", 1, 3))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 3), target: "c")
            #expect(button(rig) == episodeStreamID("c", 1, 3))
            await lockGroup(model, "d")
            await settleLong { button(rig) == episodeStreamID("c", 1, 1) }
            #expect(button(rig) == episodeStreamID("c", 1, 1))
        }
    }

    @Test func esC6aSperreDesSpendersDasZielAusDKehrtNichtWiederUeberNormaleWahl() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [
                    .init(version: "d", number: 3, position: 600, updated: 200),
                    .init(version: "c", number: 2, position: 500, updated: 100)
                ],
                versions: ["a", "b", "c", "d"], model: model
            )
            #expect(button(rig) == episodeStreamID("a", 1, 3))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("b", 1, 3))
            await lockGroup(model, "d")
            // Nach Sperre von d liefert c (Folge 2) den Stand — das alte Ziel Folge 3 kehrt nicht zurück!
            await settleLong { button(rig) == episodeStreamID("b", 1, 2) }
            #expect(button(rig) == episodeStreamID("b", 1, 2))
        }
    }

    @Test func esC10PinNachEntwertungUndEinblendenWirdNieWiederWirksam() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [
                    .init(version: "d", number: 3, position: 600, updated: 200),
                    .init(version: "c", number: 2, position: 500, updated: 100)
                ],
                versions: ["a", "b", "c", "d"]
            )
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == episodeStreamID("b", 1, 3))
            // Spender d ausblenden → Pin aus d wird dauerhaft verworfen, c (Folge 2) übernimmt.
            try hideGroup(rig, "d", hidden: true)
            await settleLong { button(rig) == episodeStreamID("b", 1, 2) }
            #expect(button(rig) == episodeStreamID("b", 1, 2))
            // Fortschritt auf d entfernen und d wieder einblenden (gleiche Ausblendungs-Menge wie am Anfang):
            // Der alte Pin (Folge 3) kehrt nie wieder zurück, es bleibt bei c (Folge 2).
            let context = ModelContext(rig.hosted.container)
            let dStream = episodeStreamID("d", 1, 3)
            for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == dStream {
                context.delete(row)
            }
            try context.save()
            let readsBeforeUnhide = rig.recorder.reads
            let finishesBeforeUnhide = rig.recorder.finishes
            try hideGroup(rig, "d", hidden: false)
            await settleLong { rig.recorder.reads > readsBeforeUnhide && rig.recorder.finishes > finishesBeforeUnhide }
            await settle()
            #expect(button(rig) == episodeStreamID("b", 1, 2))
        }
    }

    @Test func esC11AusUndWiedereinblendenBeiOffenemAndereFassungDialogEntwertetDasTicket() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [
                    .init(version: "d", number: 3, position: 600, updated: 200),
                    .init(version: "c", number: 2, position: 500, updated: 100)
                ],
                versions: ["a", "b", "c", "d"]
            )
            await settleLong { rig.probe.frames.last?.presentation != nil }
            // Während der Dialog offen ist: d aus- und wieder einblenden (Revision steigt bei gleicher Menge) und
            // Fortschritt auf d entfernen — danach ohne weiteres Ausblenden nach b wechseln.
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 3), target: "b") {
                try hideGroup(rig, "d", hidden: true)
                _ = rig.probe.hiddenGroups?.refresh(sourceID: sourceSnapshot.id, in: rig.hosted.container.mainContext)
                let context = ModelContext(rig.hosted.container)
                let dStream = episodeStreamID("d", 1, 3)
                for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == dStream {
                    context.delete(row)
                }
                try context.save()
                try hideGroup(rig, "d", hidden: false)
                _ = rig.probe.hiddenGroups?.refresh(sourceID: sourceSnapshot.id, in: rig.hosted.container.mainContext)
            }
            // Das Ticket wurde über die Revision entwertet: Auf b gilt c (Folge 2), nicht der alte Pin (Folge 3).
            await settleLong { button(rig) == episodeStreamID("b", 1, 2) }
            #expect(button(rig) == episodeStreamID("b", 1, 2))
        }
    }

    // MARK: Leser-Marke (ES-L1/L2) und Abruffehler (ES-F1 bis ES-F3)

    @Test func esL1LeserErfasstMitFreiemSpenderUndDieGruppeKehrtVorDerRueckgabeZurueck() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            // Aus- und wieder einblenden, während der Leser angehalten ist: Revision steigt → altes Ergebnis wird verworfen!
            try hideGroup(rig, "b", hidden: true)
            _ = rig.probe.hiddenGroups?.refresh(sourceID: sourceSnapshot.id, in: rig.hosted.container.mainContext)
            try hideGroup(rig, "b", hidden: false)
            _ = rig.probe.hiddenGroups?.refresh(sourceID: sourceSnapshot.id, in: rig.hosted.container.mainContext)
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.contains(false))
        }
    }

    @Test func esF3AbruffehlerAmDirektenHauptknopfStartetDieEigeneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 3, position: 600, finished: false)])
            #expect(button(rig) == episodeStreamID("a", 1, 3))
            rig.probe.hiddenGroups?.forcedRefreshFailure = true
            rig.probe.playButton?()
            #expect(rig.probe.opened.last?.streamID == episodeStreamID("a", 1, 1))
            // Im selben Moment fällt die Anzeige auf den eigenen Stand zurück.
            await settleLong { button(rig) == episodeStreamID("a", 1, 1) }
            #expect(button(rig) == episodeStreamID("a", 1, 1))
        }
    }
}
#endif
