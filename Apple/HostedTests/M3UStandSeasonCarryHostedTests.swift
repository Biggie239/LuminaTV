import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Folgenstand der M3U-Seite, Teil 3** (B-908 P5d-3b, Plan §29.29.4, §29.30): Staffelwahl mit Herkunft (ES-S1 bis ES-S4),
/// Herkunft des übernommenen Ziels über beliebig viele Wechsel (ES-C1 bis ES-C5) und die Bilder (ES-HS). Die fremde Fassung ist
/// jeweils eine **dritte** (oder vierte), damit die Zielseite den Stand von **dort** zeigt und ihr eigener Rückfall ein anderer ist.
@Suite(.serialized) @MainActor struct M3UStandSeasonCarryHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func pinModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        _ = await model.setUpPINForVersionTests("1234")
        return model
    }

    /// Sperrt die Gruppe einer Fassung und sperrt die Sitzung: die Sperrliste greift.
    private func lock(_ model: ParentalControlModel, _ key: String) async {
        _ = await model.closeLock(
            group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: group(key)), isRecognized: false
        )
        model.relock()
    }

    /// Folge 1 fertig, Folge 2 Teilstand — in der Fassung `version`.
    private func stand(_ version: String) -> [StandRow] {
        [StandRow(version: version, number: 1, finished: true), StandRow(version: version, number: 2)]
    }

    /// Staffel 1 fertig, Staffel 2 Folge 1 Teilstand — in der Fassung `version`.
    private func seasonStand(_ version: String) -> [StandRow] {
        [
            StandRow(version: version, season: 1, number: 1, finished: true), StandRow(version: version, season: 1, number: 2, finished: true),
            StandRow(version: version, season: 2, number: 1)
        ]
    }

    private func selectedSeason(_ rig: StandRig) -> String? { page(rig.hosted)?.selectedSeason }

    // MARK: Staffelwahl (E14)

    @Test func esS1AutomatischeStartstaffelFaelltImSelbenZeichnenAufDieEigeneZurueck() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: seasonStand("b"), seasons: [1: 2, 2: 2], model: model)
            #expect(selectedSeason(rig) == "Staffel 2", "automatisch aus dem Titelstand")
            let before = rig.probe.pages.count
            await lock(model, "b")
            await settleLong { selectedSeason(rig) == "Staffel 1" }
            #expect(rig.probe.pages.dropFirst(before).allSatisfy { $0.selectedSeason != "Staffel 2" }, "nie wieder ein Bild mit der Titel-Staffel")
            #expect(selectedSeason(rig) == "Staffel 1", "die eigene Startstaffel")
            await rig.hosted.close()
        }
    }

    @Test func esS2SelbstAngetippteStaffelBleibtNachDerSperre() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: seasonStand("b"), seasons: [1: 2, 2: 2], model: model)
            rig.probe.selectSeason?("Staffel 1")
            rig.probe.selectSeason?("Staffel 2")
            await settleLong { selectedSeason(rig) == "Staffel 2" }
            await lock(model, "b")
            await settleLong { rig.recorder.runEnds >= 2 }
            await settle()
            #expect(selectedSeason(rig) == "Staffel 2", "angetippt: bleibt")
            await rig.hosted.close()
        }
    }

    @Test func esS3GueltigkeitKehrtZurueckUndDieTitelStaffelStehtWieder() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: seasonStand("b"), seasons: [1: 2, 2: 2])
            #expect(selectedSeason(rig) == "Staffel 2")
            let before = rig.probe.pages.count
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.reads >= 2 && selectedSeason(rig) == "Staffel 2" }
            #expect(rig.probe.pages.dropFirst(before).contains { $0.selectedSeason == "Staffel 1" }, "zwischendurch die eigene Startstaffel")
            #expect(selectedSeason(rig) == "Staffel 2", "danach wieder die Titel-Staffel")
            await rig.hosted.close()
        }
    }

    @Test func esS4VorauswahlBestimmtDieStaffelWieHeuteAuchBeiFremdstandInStaffel2() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: seasonStand("b"), seasons: [1: 2, 2: 2], preferred: "a-1-1")
            #expect(selectedSeason(rig) == "Staffel 1", "Weiterschauen-Vorauswahl bleibt (positiv)")
            await rig.hosted.close()
        }
    }

    // MARK: Herkunft der Übernahme (F3, N2)

    @Test func esC1FremdesZielWandertNurAlsPinUndNachDerSperreGiltDerEigeneRueckfall() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: stand("c"), versions: ["a", "b", "c"], model: model)
            #expect(button(rig) == "a-1-2", "A leitet das Knopfziel aus dem Fremdstand (c) ab")
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && button(rig) == "b-1-2" }
            #expect(button(rig) == "b-1-2", "B zeigt das Ziel unter der Überlagerung")
            await lock(model, "c")
            await settleLong { button(rig) == "b-1-1" }
            #expect(button(rig) == "b-1-1" && page(rig.hosted)?.buttonAction == .play, "B: eigener Rückfall (Knopftext, Ziel)")
            rig.probe.playButton?()
            #expect(rig.probe.opened.last?.streamID == "b-1-1", "der Start öffnet das eigene Ziel")
            await rig.hosted.close()
        }
    }

    @Test func esC2UebernahmeEigenerHerkunftWieHeute() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [StandRow(version: "a", number: 1, finished: true), StandRow(version: "a", number: 2)]
            )
            #expect(button(rig) == "a-1-2")
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && page(rig.hosted)?.phase == .loaded }
            #expect(button(rig) == "b-1-2", "eigenes Ziel wird übernommen (wie heute)")
            await rig.hosted.close()
        }
    }

    @Test func esC3StaffelAusTitelstandWirdNichtFestUebernommen() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: seasonStand("c"), versions: ["a", "b", "c"], seasons: [1: 2, 2: 2], model: model)
            #expect(selectedSeason(rig) == "Staffel 2")
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && selectedSeason(rig) == "Staffel 2" }
            await lock(model, "c")
            await settleLong { selectedSeason(rig) == "Staffel 1" }
            #expect(selectedSeason(rig) == "Staffel 1", "B: nach der Sperre die eigene Startstaffel")
            await rig.hosted.close()
        }
    }

    @Test func esC4AueberBCnachCUeberDieNormaleWahlMitEntwertungAufC() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: stand("d"), versions: ["a", "b", "c", "d"], model: model)
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && button(rig) == "b-1-2" }
            try pick(rig.hosted, "c")()
            await settleLong { shownKey(rig.hosted) == "c" && button(rig) == "c-1-2" }
            #expect(button(rig) == "c-1-2", "C zeigt das Ziel unter der Überlagerung")
            await lock(model, "d")
            await settleLong { button(rig) == "c-1-1" }
            #expect(button(rig) == "c-1-1" && page(rig.hosted)?.buttonAction == .play, "C: eigener Rückfall, nicht das alte Ziel")
            await rig.hosted.close()
        }
    }

    /// Der gescheiterte Start vom Hauptknopf und „Andere Fassung“ → Wahl im Dialog (wie im Bestand `fail`).
    private func failAndChoose(_ rig: StandRig, failed: EpisodeNumbering?, target: String) async throws {
        let play = try #require(rig.probe.playButton)
        play()
        let offer = try #require(rig.probe.otherVersion.offer?())
        offer.choose(.init(episode: failed))
        let id = try #require(rig.probe.otherVersion.closedByPress)
        let dismiss = try #require(rig.probe.otherVersion.dismissed)
        dismiss()
        let disappeared = try #require(rig.probe.otherVersion.disappeared)
        disappeared(id)
        await settleLong { rig.probe.otherVersion.dialogs.last?.entries != nil }
        let dialog = try #require(rig.probe.otherVersion.dialogs.last)
        dialog.choose(menuID(target))
        await settleLong { shownKey(rig.hosted) == target && page(rig.hosted)?.phase == .loaded }
    }

    @Test func esC5AueberBCnachCUeberAndereFassungNachGescheitertemStartMitEntwertungAufC() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: stand("d"), versions: ["a", "b", "c", "d"], model: model)
            await settleLong { button(rig) == "a-1-2" }
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b")
            await settleLong { button(rig) == "b-1-2" }
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "c")
            await settleLong { button(rig) == "c-1-2" }
            #expect(button(rig) == "c-1-2", "C zeigt das Ziel unter der Überlagerung")
            await lock(model, "d")
            await settleLong { button(rig) == "c-1-1" }
            #expect(button(rig) == "c-1-1" && page(rig.hosted)?.buttonAction == .play, "C: eigener Rückfall (positiv)")
            await rig.hosted.close()
        }
    }

    // MARK: Bilder (ES-HS)

    @Test func esHSBilderGesehenUndTeilstandMitBalken() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: stand("b"), frameHeight: 1_700)
            #expect(finishedShown(rig, "a-1-1") == true && positionShown(rig, "a-1-2") == 600)
            await standShot(rig, name: "ES-HS-M-1-gesehen-ueber-andere-fassung")
            await rig.hosted.close()
        }
        try await withDebugGate(true) {
            // Zweites Bild: nur ein Teilstand in der anderen Fassung (Balken und Restzeit), nichts „Gesehen“.
            let rig = try await standRig(rows: [StandRow(number: 2, position: 900)], frameHeight: 1_700)
            #expect(finishedShown(rig, "a-1-1") != true && positionShown(rig, "a-1-2") == 900)
            await standShot(rig, name: "ES-HS-M-2-teilstand-mit-balken")
            await rig.hosted.close()
        }
    }
}
#endif
