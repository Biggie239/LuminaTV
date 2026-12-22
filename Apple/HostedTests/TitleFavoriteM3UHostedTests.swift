import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Titel-Stern der gehosteten M3U-Serienseite** (B-908 P5b-3b, Plan §29.23.5 TF-H8.x, §29.24 D2/D6): wie
/// `TitleFavoriteSeriesHostedTests`, aber mit Verzeichnis-Deck und Verzeichnis-Anker (Serienschlüssel statt Stream-Kennung).
/// Der Einstieg wird über den Navigationsstand des Hosts ausgetauscht (äußere Identität, D2).
@Suite(.serialized) @MainActor struct TitleFavoriteM3UHostedTests: M3UVersionWorld, StarScenarios {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func seed(ids: [String], rows: [String]) -> (ModelContainer) throws -> Void {
        let source = sourceSnapshot.id
        let group = group
        return { container in
            let context = ModelContext(container)
            let row = Source(kind: .m3uURL, displayName: "Test", credentialRef: UUID())
            row.id = source
            context.insert(row)
            let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
            for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(TitleFavoriteSeriesHosted.generation, for: kind) }
            meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
            context.insert(meta)
            for id in ids {
                context.insert(CachedSeries(
                    sourceID: source, groupTitle: group(id), seriesKey: id, displayTitle: "Serie \(id)", importOrder: 0,
                    generation: TitleFavoriteSeriesHosted.generation, titleKey: TitleFavoriteSeriesHosted.directoryKey
                ))
            }
            for id in rows {
                context.insert(FavoriteChannel(
                    channelStreamID: "", sourceID: source, kind: .series, seriesKey: id, seriesGroupTitle: group(id)
                ))
            }
            try context.save()
        }
    }

    func make(_ setup: StarSetup) throws -> StarRig {
        let reader = DirectoryDeckReader()
        let script = M3ULoadScript()
        for entry in setup.ids {
            reader.set(.deck(SeriesDirectoryDeck(
                entry: dirRef(entry), titleKey: TitleFavoriteSeriesHosted.directoryKey,
                generation: TitleFavoriteSeriesHosted.generation, versions: setup.ids.map(dirRow)
            )), for: dirRef(entry))
            script.set(episodes(entry, seasons: [1: 2]), for: dirRef(entry))
        }
        let hosted = try hostM3U(reader: reader, script: script, model: setup.model, size: setup.size, seed: seed(ids: setup.ids, rows: setup.rows))
        hosted.probe.favorite.titleStarGate = {
            TitleGroupingReleaseGate.$testOverride.withValue(true) { TitleGroupingReleaseGate.snapshot.isOpen }
        }
        if setup.attachScene, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            hosted.window.windowScene = scene
        }
        if setup.dark { hosted.window.overrideUserInterfaceStyle = .dark }
        let navigator = hosted.navigator
        let probe = hosted.probe
        let menu = { (key: String) in DetailDirectoryVisit.menuID(self.dirRef(key)) }
        return StarRig(
            recorder: hosted.probe.favorite, window: hosted.window, container: hosted.container, sourceID: sourceSnapshot.id,
            model: hosted.model, deckKey: TitleFavoriteSeriesHosted.directoryKey,
            readCalls: { reader.calls.count }, holdNextRead: { reader.holdNext($0) }, releaseRead: { reader.release() },
            pick: { key in
                guard let target = probe.frames.last(where: { $0.presentation != nil }), let token = target.presentation?.token
                else { return nil }
                return { target.choose(DetailVersionChoice(streamID: menu(key), token: token)) }
            },
            shown: {
                guard let id = probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id else { return nil }
                return ["a", "b", "c"].first { menu($0) == id }
            },
            swapEntry: { navigator.series = dirRow($0) },
            reload: { probe.reload },
            loadCalls: { script.calls.count },
            watchRemember: { probe.remember = $0; probe.recordsOnly = true },
            playButton: { probe.pages.last.map { $0.phase == .loaded && $0.buttonEpisode != nil } == true ? probe.playButton : nil },
            began: { probe.began }
        )
    }

    @Test func gs11M3USerieEinzelfassungLeuchtetUeberEntfernte() async throws { try await scenarioSingleVersionLightsViaGone(directory: true) }

    @Test func tfH8_1SternGefuelltUeberEineAndereFassung() async throws { try await scenarioFilledViaOtherVersion() }
    @Test func tfH8_1bTippMitMitgliedEntferntDenTitel() async throws { try await scenarioTapWithMemberRemovesTitle() }
    @Test func tfH8_1cTippOhneMitgliedSetztDenUrsprungMitDeckKennung() async throws { try await scenarioTapWithoutMemberSetsOriginWithDeckKey() }
    @Test func tfH8_2GesperrteFassungFuelltNicht() async throws { try await scenarioLockedVersionDoesNotFill() }
    @Test func tfH8_3TippDannSeitenwechselSchreibtNichts() async throws { try await scenarioTapThenSwitchWritesNothing() }
    @Test func tfH8_4AbaSchreibtNichtsFuerDenAltenTipp() async throws { try await scenarioABAKeepsOldTapRetired() }
    @Test func tfH8_4bAlteAktionImSelbenZugNachDemWechselSchreibtNichts() async throws { try await scenarioStaleActionInSameTurnAfterSwitch() }
    @Test func tfH8_4cAlteAktionVerdraengtDenAktuellenTippNicht() async throws { try await scenarioStaleActionDoesNotDisplaceLiveTap() }
    @Test func tfH8_4dErsetzteHuelleEroeffnetKeineRunde() async throws { try await scenarioReplacedEntryOpensNoRound() }
    @Test func tfH8_4eErteilterTippSchliesstNachEinstiegswechselAb() async throws { try await scenarioGrantedTapCompletesAfterEntryReplaced() }
    @Test func tfH8_4fAlteFassungsaktionNachEinstiegswechselLaesstTippUnberuehrt() async throws {
        try await scenarioStaleVersionChoiceAfterEntryReplacedKeepsTap()
    }
    @Test func tfH8_4gAlterBeginnNachEinstiegswechselMerktNichts() async throws { try await scenarioStaleRememberAfterEntryReplacedWritesNothing() }
    @Test func tfH8_5SchreibOeffnerZuAufMitWartendemTippSchreibtNichts() async throws { try await scenarioWriteGateClosedAndOpenedAgainRejects() }
    @Test func tfH8_6LeseTorZuHatDenBasisSternUndNullAufrufe() async throws { try await scenarioReadGateClosedKeepsBaseStar() }
    @Test func tfH8_6bEineFassungBehaeltDenBasisStern() async throws { try await scenarioSingleVersionKeepsBaseStar() }
    @Test func tfH8_6cAuswahlNahtZuHatDenBasisStern() async throws { try await scenarioClosedSelectionGateKeepsBaseStar() }
    @Test func tfH8_6dNutzerschalterAusHatDenBasisStern() async throws { try await scenarioUserSwitchOffKeepsBaseStar() }
    @Test func tfH8_6eDeckEntwertetFaelltZurueckUndKehrtWieder() async throws { try await scenarioInvalidatedDeckFallsBackThenRecovers() }
    @Test func tfH8_9aSperreAusDerTippLaeuftBeiHintergrundZuEnde() async throws { try await scenarioBackgroundWithoutLockChangeCompletes() }
    @Test func tfH8_9cEntsperrtWechselVorDerAnmeldungLehntAb() async throws { try await scenarioUnlockedChangeBeforeRegistrationRejects() }
    @Test func tfH8_10TippAufVeralteterDarstellungSchreibtNichts() async throws { try await scenarioStalePresentationWritesNothing() }
    @Test func tfH8_11NeuladenBeiWartendemTippWendetDenTippAn() async throws { try await scenarioReloadDuringWaitingTapApplies() }
    @Test func tfHS8BildbelegeDesTitelSternsDerM3USeite() async throws { try await scenarioScreenshots(prefix: "tfhs8") }
}
#endif
