import Foundation
import Testing
@testable import IPTVDesignSystem

/// Ansichtswahl einer Live-Kategorie (B-878, B-898 R8b-2): `LiveCategoryLayout` (drei Zweige) und `LiveCategoryChoice` (zwei Werte).
@Suite
struct LiveCategoryLayoutTests {
    private static let signals: [SourceProgrammeSignal] = [.unknown, .available, .absent, .unreadable]

    @Test func storageKeysArePinned() {
        #expect(LiveCategoryLayout.storageKey == "liveCategoryLayout")
        #expect(LiveCategoryChoice.programmeStorageKey == "liveCategoryShowsProgramme")
    }

    @Test func rawValuesArePinned() {
        #expect(LiveCategoryLayout.list.rawValue == "list")
        #expect(LiveCategoryLayout.grid.rawValue == "grid")
        #expect(LiveCategoryLayout.plain.rawValue == "plain")
        #expect(LiveCategoryView.list.rawValue == "list")
        #expect(LiveCategoryView.grid.rawValue == "grid")
    }

    // MARK: Altwerte

    /// Nichts gespeichert: Liste mit Programm.
    @Test func nothingStoredIsListWithProgramme() {
        #expect(LiveCategoryChoice(storedView: nil, storedProgramme: nil) == .standard)
        #expect(LiveCategoryChoice(storedView: "", storedProgramme: "") == .standard)
        #expect(LiveCategoryChoice(storedView: "carousel", storedProgramme: "maybe") == .standard)
    }

    /// Der Altwert „EPG aus“ (`plain` unter dem Ansichtsschlüssel) heißt Liste, Programm aus.
    @Test func legacyPlainMapsToListWithoutProgramme() {
        let choice = LiveCategoryChoice(storedView: "plain", storedProgramme: nil)
        #expect(choice == LiveCategoryChoice(view: .list, showsProgramme: false))
        #expect(choice.layout(signal: .available) == .plain)
    }

    /// Die übrigen Altwerte (Liste, Raster) behalten das Programm an.
    @Test func legacyListAndGridKeepTheProgramme() {
        #expect(LiveCategoryChoice(storedView: "list", storedProgramme: nil).showsProgramme)
        #expect(LiveCategoryChoice(storedView: "grid", storedProgramme: nil) == LiveCategoryChoice(view: .grid, showsProgramme: true))
    }

    /// Ist der zweite Schlüssel gesetzt, gilt er — auch gegen einen noch stehenden Altwert.
    @Test func theSecondKeyWinsOverTheLegacyValue() {
        #expect(LiveCategoryChoice(storedView: "plain", storedProgramme: "on").showsProgramme)
        #expect(!LiveCategoryChoice(storedView: "list", storedProgramme: "off").showsProgramme)
        #expect(!LiveCategoryChoice(storedView: "grid", storedProgramme: "off").showsProgramme)
    }

    /// Schreiben und wieder Lesen verliert nichts (alle Kombinationen), und eine geschriebene Wahl ist nie `plain`.
    @Test(arguments: LiveCategoryView.allCases, [true, false])
    func storedValuesRoundTrip(view: LiveCategoryView, showsProgramme: Bool) {
        let choice = LiveCategoryChoice(view: view, showsProgramme: showsProgramme)
        #expect(LiveCategoryChoice(storedView: choice.storedView, storedProgramme: choice.storedProgramme) == choice)
        #expect(choice.storedView != LiveCategoryLayout.plain.rawValue)
    }

    /// Das Ablösen des Altwerts: Wer aus „EPG aus“ ins Raster wechselt, behält „Programm aus“, und nach der Rückkehr zur
    /// Liste ist das Programm weiter aus (N5 = a).
    @Test func changingTheViewOutOfALegacyPlainKeepsTheProgrammeOff() {
        var choice = LiveCategoryChoice(storedView: "plain", storedProgramme: nil)
        choice.view = .grid
        let written = LiveCategoryChoice(storedView: choice.storedView, storedProgramme: choice.storedProgramme)
        #expect(written == LiveCategoryChoice(view: .grid, showsProgramme: false))
        var back = written
        back.view = .list
        #expect(back.layout(signal: .available) == .plain)
    }

    // MARK: Abbildung auf die drei Zweige — alle Kombinationen

    @Test(arguments: LiveCategoryView.allCases, [true, false])
    func mappingCoversEveryCombination(view: LiveCategoryView, showsProgramme: Bool) {
        for signal in Self.signals {
            let layout = LiveCategoryChoice(view: view, showsProgramme: showsProgramme).layout(signal: signal)
            let expected: LiveCategoryLayout
            if view == .grid, signal == .available {
                expected = .grid
            } else {
                expected = showsProgramme ? .list : .plain
            }
            #expect(layout == expected, "\(view), Programm \(showsProgramme), \(signal)")
        }
    }

    /// Das Raster gibt es nur mit nachweislich vorhandenen Programmdaten; unbekannt, fehlend und nicht lesbar sind Liste.
    @Test func theGridNeedsProgrammeDataThatIsKnownToExist() {
        let choice = LiveCategoryChoice(view: .grid, showsProgramme: true)
        #expect(choice.layout(signal: .available) == .grid)
        for signal in [SourceProgrammeSignal.unknown, .absent, .unreadable] {
            #expect(choice.layout(signal: signal) == .list, "\(signal)")
        }
    }

    /// Der Rasterwunsch bleibt gespeichert: Auf dem Weg unbekannt → vorhanden wechselt nur der Zweig, nicht die Wahl.
    @Test func unknownThenAvailableKeepsTheStoredChoiceAndSwitchesTheBranch() {
        let choice = LiveCategoryChoice(storedView: "grid", storedProgramme: "off")
        #expect(choice.layout(signal: .unknown) == .plain)
        #expect(choice.layout(signal: .available) == .grid)
        #expect(choice == LiveCategoryChoice(view: .grid, showsProgramme: false))
    }

    /// Lesefehler und Rückkehr zu einer Quelle mit Programm: Die Wahl überlebt, das Raster ist sofort wieder da.
    @Test func aReadFailureAndTheReturnToASourceWithProgrammeKeepTheChoice() {
        let choice = LiveCategoryChoice(view: .grid, showsProgramme: true)
        let signals: [SourceProgrammeSignal] = [
            SourceProgrammeSignal(readResult: .success(true)),
            SourceProgrammeSignal(readResult: .failure(CancellationError())),
            SourceProgrammeSignal(readResult: .success(false)),
            SourceProgrammeSignal(readResult: .success(true))
        ]
        #expect(signals.map { choice.layout(signal: $0) } == [.grid, .list, .list, .grid])
    }

    // MARK: Zeilenhöhe folgt dem Zweig (Fassung 2, F3)

    /// Sichtbarer Zweig, aktiver Speicher und Zeilenhöhe stimmen für jede Kombination überein: Der Speicher läuft genau im
    /// Zweig `.list`, und dessen Zeilenhöhe ist kompakt nur bei nachweislich fehlendem Programm.
    @Test(arguments: LiveCategoryView.allCases, [true, false])
    func branchStoreAndRowHeightAgree(view: LiveCategoryView, showsProgramme: Bool) {
        for signal in Self.signals {
            let layout = LiveCategoryChoice(view: view, showsProgramme: showsProgramme).layout(signal: signal)
            let storeRuns = layout == .list
            let mode = ChannelRowLayoutMode.resolve(showsProgramme: storeRuns, signal: signal)
            switch layout {
            case .list: #expect(mode == (signal == .absent ? .compact : .programmeBlock), "\(signal)")
            case .plain: #expect(mode == .compact, "\(signal)")
            case .grid: #expect(signal == .available)
            }
        }
    }

    // MARK: Angebot

    @Test func theSwitcherIsOfferedOnlyWithProgrammeDataThatIsKnownToExist() {
        #expect(LiveCategoryChoice.offeredViews(signal: .available) == [.list, .grid])
        for signal in [SourceProgrammeSignal.unknown, .absent, .unreadable] {
            #expect(LiveCategoryChoice.offeredViews(signal: signal).isEmpty, "\(signal)")
        }
    }

    @Test func theProgrammeSwitchAppliesUnlessTheSourceHasNone() {
        #expect(LiveCategoryChoice.programmeSwitchApplies(signal: .available))
        #expect(LiveCategoryChoice.programmeSwitchApplies(signal: .unknown))
        #expect(LiveCategoryChoice.programmeSwitchApplies(signal: .unreadable))
        #expect(!LiveCategoryChoice.programmeSwitchApplies(signal: .absent))
    }

    /// B-982: Im Raster ist das Programm immer zu sehen, also zeigt der ausgegraute Schalter „an“ — egal, was für die Liste
    /// gespeichert ist. Überall sonst (auch bei einem Rasterwunsch, der als Liste wirkt) zeigt er den gespeicherten Wert.
    @Test(arguments: LiveCategoryView.allCases, [true, false])
    func theProgrammeSwitchShowsOnInTheGridAndTheStoredValueElsewhere(view: LiveCategoryView, showsProgramme: Bool) {
        let choice = LiveCategoryChoice(view: view, showsProgramme: showsProgramme)
        for signal in Self.signals {
            let expected = (view == .grid && signal == .available) ? true : showsProgramme
            #expect(choice.programmeSwitchShowsOn(signal: signal) == expected, "\(signal)")
        }
    }

    /// B-982: Liste ohne Programm → Raster → Liste. Im Raster steht das Häkchen, danach gilt wieder „aus“.
    @Test func theListSettingReturnsAfterTheGrid() {
        var choice = LiveCategoryChoice(view: .list, showsProgramme: false)
        #expect(!choice.programmeSwitchShowsOn(signal: .available))
        choice.view = .grid
        #expect(choice.programmeSwitchShowsOn(signal: .available))
        #expect(choice.storedProgramme == "off")
        choice.view = .list
        #expect(!choice.programmeSwitchShowsOn(signal: .available))
    }
}
