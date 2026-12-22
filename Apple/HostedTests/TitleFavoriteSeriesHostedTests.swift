import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Titel-Stern der gehosteten Xtream-Serienseite** (B-908 P5b-3b, Plan §29.23.5 TF-H7.x, §29.24 D2/D6): am **echten
/// Stern der Seite** über die Prüfnaht (`TitleFavoriteRecorder`). Schreibende Tests lösen den Tipp innerhalb von
/// `TitleGroupingReleaseGate.$testOverride` aus (C4). Ordnung nur über Halter, Quittungen und Zähler, nie über Wartezeiten.
@Suite(.serialized) @MainActor struct TitleFavoriteSeriesHostedTests: SeriesVersionWorld, StarScenarios {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Die Seite behauptet eine andere Kennung als das Deck (TF-H7.1c).
    private func claimedRow(_ id: String) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: "Serie \(id)", groupTitle: id == "a" ? "DE | Serien" : "EN | Series \(id)", kind: .series,
            sourceID: sourceSnapshot.id, titleKey: TitleFavoriteSeriesHosted.claimedKey
        )
    }

    private func seed(ids: [String], rows: [String]) -> (ModelContainer, DetailMetadataStore) throws -> Void {
        let source = sourceSnapshot.id
        return { container, _ in
            let context = ModelContext(container)
            let row = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
            row.id = source
            context.insert(row)
            let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
            for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(TitleFavoriteSeriesHosted.generation, for: kind) }
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
            context.insert(meta)
            for id in ids {
                context.insert(CachedChannel(
                    streamID: id, name: "Serie \(id)", groupTitle: "Frei", kind: .series, sourceID: source,
                    generation: TitleFavoriteSeriesHosted.generation, titleKey: TitleFavoriteSeriesHosted.streamKey
                ))
            }
            for id in rows { context.insert(FavoriteChannel(channelStreamID: id, sourceID: source, kind: .series)) }
            try context.save()
        }
    }

    func make(_ setup: StarSetup) throws -> StarRig {
        let reader = DetailVersionDeckReader()
        let script = SeriesLoadScript()
        let source = sourceSnapshot.id
        for entry in setup.ids {
            reader.set(.deck(TitleVersionDeck(
                entry: .series(sourceID: source, streamID: entry),
                scope: TitleVersionLookup.Scope(sourceID: source, kind: .series, titleKey: TitleFavoriteSeriesHosted.streamKey),
                generation: TitleFavoriteSeriesHosted.generation, versions: setup.ids.map { seriesRow($0) }
            )), for: entry)
            script.set(seriesInfo(base: 100, seasons: [1: 2]), for: entry)
        }
        let hosted = try hostSeries(
            reader: reader, script: script, model: setup.model, size: setup.size, seed: seed(ids: setup.ids, rows: setup.rows)
        )
        hosted.navigator.snapshot = claimedRow("a")
        hosted.probe.favorite.titleStarGate = {
            TitleGroupingReleaseGate.$testOverride.withValue(true) { TitleGroupingReleaseGate.snapshot.isOpen }
        }
        if setup.attachScene, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            hosted.window.windowScene = scene
        }
        if setup.dark { hosted.window.overrideUserInterfaceStyle = .dark }
        let navigator = hosted.navigator
        let probe = hosted.probe
        return StarRig(
            recorder: hosted.probe.favorite, window: hosted.window, container: hosted.container, sourceID: source,
            model: hosted.model, deckKey: TitleFavoriteSeriesHosted.streamKey,
            readCalls: { reader.calls.count }, holdNextRead: { reader.holdNext($0) }, releaseRead: { reader.release() },
            pick: { id in
                guard let target = probe.frames.last(where: { $0.presentation != nil }), let token = target.presentation?.token
                else { return nil }
                return { target.choose(DetailVersionChoice(streamID: id, token: token)) }
            },
            shown: { probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id },
            swapEntry: { navigator.snapshot = claimedRow($0) },
            reload: { probe.reload },
            loadCalls: { probe.loadRuns },
            watchRemember: { probe.remember = $0; probe.recordsOnly = true },
            playButton: { probe.pages.last.map { $0.phase == .loaded && $0.buttonEpisode != nil } == true ? probe.playButton : nil },
            began: { probe.began }
        )
    }

    // MARK: TF-H7.1, .1b, .1c, .2: Anzeige und Absicht

    @Test func gs10XtreamSerieEinzelfassungLeuchtetUeberEntfernte() async throws { try await scenarioSingleVersionLightsViaGone(directory: false) }

    @Test func tfH7_1SternGefuelltUeberEineAndereFassung() async throws { try await scenarioFilledViaOtherVersion() }
    @Test func tfH7_1bTippMitMitgliedEntferntDenTitel() async throws { try await scenarioTapWithMemberRemovesTitle() }
    @Test func tfH7_1cTippOhneMitgliedSetztDenUrsprungMitDeckKennung() async throws { try await scenarioTapWithoutMemberSetsOriginWithDeckKey() }
    @Test func tfH7_2GesperrteFassungFuelltNicht() async throws { try await scenarioLockedVersionDoesNotFill() }

    // MARK: TF-H7.3, .4, .4b, .4c: Fassungswechsel

    @Test func tfH7_3TippDannSeitenwechselSchreibtNichts() async throws { try await scenarioTapThenSwitchWritesNothing() }
    @Test func tfH7_4AbaSchreibtNichtsFuerDenAltenTipp() async throws { try await scenarioABAKeepsOldTapRetired() }
    @Test func tfH7_4bAlteAktionImSelbenZugNachDemWechselSchreibtNichts() async throws { try await scenarioStaleActionInSameTurnAfterSwitch() }
    @Test func tfH7_4cAlteAktionVerdraengtDenAktuellenTippNicht() async throws { try await scenarioStaleActionDoesNotDisplaceLiveTap() }

    // MARK: TF-H7.4d, .4e: Einstieg ersetzt (D2)

    @Test func tfH7_4dErsetzteHuelleEroeffnetKeineRunde() async throws { try await scenarioReplacedEntryOpensNoRound() }
    @Test func tfH7_4eErteilterTippSchliesstNachEinstiegswechselAb() async throws { try await scenarioGrantedTapCompletesAfterEntryReplaced() }

    @Test func tfH7_4fAlteFassungsaktionNachEinstiegswechselLaesstTippUnberuehrt() async throws {
        try await scenarioStaleVersionChoiceAfterEntryReplacedKeepsTap()
    }
    @Test func tfH7_4gAlterBeginnNachEinstiegswechselMerktNichts() async throws { try await scenarioStaleRememberAfterEntryReplacedWritesNothing() }

    // MARK: TF-H7.5: Schreib-Öffner

    @Test func tfH7_5SchreibOeffnerZuAufMitWartendemTippSchreibtNichts() async throws { try await scenarioWriteGateClosedAndOpenedAgainRejects() }

    // MARK: TF-H7.6 bis .6e: Auswahl

    @Test func tfH7_6LeseTorZuHatDenBasisSternUndNullAufrufe() async throws { try await scenarioReadGateClosedKeepsBaseStar() }
    @Test func tfH7_6bEineFassungBehaeltDenBasisStern() async throws { try await scenarioSingleVersionKeepsBaseStar() }
    @Test func tfH7_6cAuswahlNahtZuHatDenBasisStern() async throws { try await scenarioClosedSelectionGateKeepsBaseStar() }
    @Test func tfH7_6dNutzerschalterAusHatDenBasisStern() async throws { try await scenarioUserSwitchOffKeepsBaseStar() }
    @Test func tfH7_6eDeckEntwertetFaelltZurueckUndKehrtWieder() async throws { try await scenarioInvalidatedDeckFallsBackThenRecovers() }

    // MARK: TF-H7.9a, .9c, .10, .11

    @Test func tfH7_9aSperreAusDerTippLaeuftBeiHintergrundZuEnde() async throws { try await scenarioBackgroundWithoutLockChangeCompletes() }
    @Test func tfH7_9cEntsperrtWechselVorDerAnmeldungLehntAb() async throws { try await scenarioUnlockedChangeBeforeRegistrationRejects() }
    @Test func tfH7_10TippAufVeralteterDarstellungSchreibtNichts() async throws { try await scenarioStalePresentationWritesNothing() }
    @Test func tfH7_11NeuladenBeiWartendemTippWendetDenTippAn() async throws { try await scenarioReloadDuringWaitingTapApplies() }

    // MARK: TF-HS7: Bildbelege (E9)

    @Test func tfHS7BildbelegeDesTitelSternsDerXtreamSeite() async throws { try await scenarioScreenshots(prefix: "tfhs7") }
}
#endif
