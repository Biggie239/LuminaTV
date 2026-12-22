import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Stern folgt dem Schalter** (B-908 P7-4, Plan §31.2 D, §31.8 SW1 bis SW8, SW-V; Nutzerentscheid E37 c): Legt der Nutzer
/// den Schalter „Titel zusammenfassen“ um, während eine Detailseite offen ist, wechselt **nur der Stern** sofort zwischen
/// Titel-Stern und Basis-Stern. Betriebsart, Besuch, Besitz, Fassungsknopf und Merken bleiben, wie die Seite geöffnet wurde (D3).
/// Ordnung nur über Halter, Quittungen und Zähler, nie über Wartezeiten. Alle Titel und Kennungen sind erfunden.
@MainActor enum StarSwitch {
    /// Ein unbeteiligter Schlüssel für SW8 (kein Nutzerschalter).
    static let unrelatedKey = "titleStarSwitchTestUnrelated"

    static func set(_ value: Bool?) {
        if let value { TitleGroupingUserSetting.setEnabled(value) } else {
            TitleGroupingUserSetting.reset()
        }
    }

    /// Setzt den Nutzerschalter für die Dauer des Tests und stellt den vorigen Stand wieder her.
    static func with<T>(_ value: Bool?, _ body: () async throws -> T) async rethrows -> T {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
        defer {
            if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                TitleGroupingUserSetting.reset()
            }
            defaults.removeObject(forKey: unrelatedKey)
        }
        set(value)
        return try await body()
    }
}

// MARK: - Filmseite (SW1 bis SW4, SW6, SW8, SW-V)

@Suite(.serialized) @MainActor struct TitleStarSwitchFilmHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func ready(_ hosted: DetailVersionHosted) async { await settle { hosted.probe.favoriteFrames.last != nil } }

    /// Öffnet die Seite und wartet, bis sie ruht: Erst danach zählt eine Zeichnung als Folge des Schalters.
    private func open(rows: [String] = []) async throws -> (DetailVersionHosted, ModelContainer) {
        let reader = DetailVersionDeckReader()
        favProvide(reader, ids: ["a", "b"])
        let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, rows: rows)
        await ready(hosted)
        await settle()
        return (hosted, container)
    }

    /// SW1: Schalter aus → der Basis-Stern steht sofort (Quittung `observeBaseStar` ohne weiteren Anlass); der Fassungsknopf bleibt (D3).
    @Test func sw1SchalterAusZeigtSofortDenBasisSternUndLaesstDenFassungsknopf() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, _) = try await open()
                let titleFrames = hosted.probe.favoriteFrames.count
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                #expect(hosted.probe.baseStarFrames > base, "der Basis-Stern steht ohne weiteren Anlass")
                #expect(hosted.probe.favoriteFrames.count == titleFrames, "kein weiterer Titel-Stern gebaut")
                await settle()
                #expect(hosted.probe.frames.last?.presentation != nil, "D3: der Fassungsknopf bleibt")
                #expect(choice(hosted, "b") != nil)
                await hosted.close()
            }
        }
    }

    /// SW2 (im Rig): Der Basis-Stern ist ein Leistenknopf ohne Prüfnaht und im Rig nicht antippbar (sein Tipp bleibt Sache der
    /// Geräteabnahme). Belegt wird die andere Hälfte: Der **alte** Titel-Stern ist tot — sein Tipp nach „aus“ eröffnet keine Runde und
    /// schreibt keine Zeile (Prüfung am Tipp; die Annahme im Repository belegt der Pakettest `TitleFavoriteSwitch`).
    @Test func sw2AlterTitelSternSchreibtNachSchalterAusNichts() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, container) = try await open()
                let stale = hosted.probe.favoriteFrames.count - 1
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                favTap(hosted, index: stale)
                await settle()
                #expect(hosted.probe.favoriteTaps == [false], "keine Runde eröffnet")
                #expect(hosted.probe.favoriteOutcomes.isEmpty)
                #expect(try favRows(container).isEmpty, "keine Zeile")
                await hosted.close()
            }
        }
    }

    /// SW3: Schalter wieder an → der Titel-Stern ist zurück.
    @Test func sw3SchalterWiederAnBringtDenTitelSternZurueck() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, _) = try await open()
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                let titleFrames = hosted.probe.favoriteFrames.count
                StarSwitch.set(true)
                await settle { hosted.probe.favoriteFrames.count > titleFrames }
                #expect(hosted.probe.favoriteFrames.count > titleFrames, "der Titel-Stern ist zurück")
                #expect(hosted.probe.favoriteFrames.last?.isFavorite == false)
                await hosted.close()
            }
        }
    }

    /// SW4: Tipp unterwegs (Halter vor dem Repository), Schalter aus und wieder an → `retire()`: das späte Ergebnis wird
    /// abgelehnt (`.round`), schreibt nichts und setzt die Anzeige nicht. Ohne `retire()` schriebe die alte Runde.
    @Test func sw4TippUnterwegsDannSchalterwechselWirdZurueckgezogen() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, container) = try await open()
                let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
                await favWaitHolder(holder)
                favTap(hosted)
                await favWaitQueued(source: sourceSnapshot.id)
                #expect(hosted.probe.favoriteTaps == [true])
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                let titleFrames = hosted.probe.favoriteFrames.count
                StarSwitch.set(true)
                await settle { hosted.probe.favoriteFrames.count > titleFrames }
                await holder.finish()
                await settle { hosted.probe.favoriteOutcomes.count >= 1 }
                #expect(hosted.probe.favoriteOutcomes == [.rejected(.round)], "die Runde des alten Tipps ist zurückgezogen")
                #expect(try favRows(container).isEmpty)
                await settle()
                #expect(hosted.probe.favoriteFrames.last?.isFavorite == false, "das späte Ergebnis setzt die Anzeige nicht")
                await hosted.close()
            }
        }
    }

    /// SW6: Besitz und Merken. Eine vor dem Wechsel gehaltene Fassungswahl wirkt danach noch (der Einstieg gehört derselben
    /// Hülle), und ein laufendes Merken schreibt wie heute genau einmal.
    @Test func sw6BesitzBleibtUndLaufendesMerkenSchreibtEinmal() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let caught = PlaybackMemoHostedTests.Catch()
                let (hosted, _) = try await open()
                hosted.probe.recordsOnly = true
                hosted.probe.remember = caught.seam
                await settle { hosted.probe.play != nil }
                let press = try #require(hosted.probe.play)
                press(.automatic)
                let began = try #require(hosted.probe.began)
                let (toB, choose) = try #require(choice(hosted, "b"))
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                began(nil)
                #expect(caught.calls.count == 1, "das laufende Merken schreibt wie heute genau einmal")
                choose(toB)
                await settle { shownID(hosted) == "b" }
                #expect(shownID(hosted) == "b", "die Fassungswahl vor dem Wechsel gilt weiter: derselbe Einstieg, keine neue Hülle")
                await hosted.close()
            }
        }
    }

    /// SW8: Ohne Wechsel des Schalters kein `retire()`: ein anderer Schlüssel und ein gleicher Wert ziehen den Tipp nicht zurück.
    @Test func sw8OhneWechselKeinRetire() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, container) = try await open()
                let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
                await favWaitHolder(holder)
                favTap(hosted)
                await favWaitQueued(source: sourceSnapshot.id)
                UserDefaults.standard.set("x", forKey: StarSwitch.unrelatedKey)
                StarSwitch.set(true)
                await settle()
                await holder.finish()
                await settle { hosted.probe.favoriteOutcomes.count >= 1 }
                #expect(hosted.probe.favoriteOutcomes == [.applied], "kein Wechsel: die Runde bleibt gültig")
                #expect(try favRows(container) == ["a"])
                await hosted.close()
            }
        }
    }

    /// SW2b (Aus, An mit gerendertem Zwischenzustand): Ein vor dem Ausschalten gebauter Tipp wird erst nach dem Wiedereinschalten
    /// ausgelöst, und ein anderer Fassungsfavorit hat sich dazwischen geändert. Der alte Stern eröffnet keine neue Runde; der
    /// Favoritenbestand bleibt wie er war. Rot, wenn der Tipp die Wechsel-Epoche nicht prüft (er beginge eine Runde).
    @Test func sw2bAlterTippNachAusUndAnEroeffnetKeineRunde() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, container) = try await open()
                let stale = hosted.probe.favoriteFrames.count - 1
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                let titleFrames = hosted.probe.favoriteFrames.count
                StarSwitch.set(true)
                await settle { hosted.probe.favoriteFrames.count > titleFrames }
                let context = ModelContext(container)
                context.insert(FavoriteChannel(channelStreamID: "b", sourceID: sourceSnapshot.id, kind: .vod))
                try context.save()
                favTap(hosted, index: stale)
                await settle()
                #expect(hosted.probe.favoriteTaps == [false], "der alte Stern eröffnet keine Runde")
                #expect(hosted.probe.favoriteOutcomes.isEmpty)
                #expect(try favRows(container) == ["b"], "der Bestand bleibt, wie er war")
                await hosted.close()
            }
        }
    }

    /// SW-V (Anzeigezustand des Basis-Sterns), Fall 1: Die Zeile liegt auf Fassung b, geöffnet ist a. Nach „aus“ steht der Basis-Stern
    /// der Fassung a **leer**; nach „an“ ist der Titel-Stern wieder da und gefüllt.
    @Test func swVBasisSternIstLeerWennNurEineAndereFassungImFavoritLiegt() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, _) = try await open(rows: ["b"])
                #expect(hosted.probe.favoriteFrames.last?.isFavorite == true, "Titel-Stern gefüllt")
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                await settle { !hosted.probe.baseStates.isEmpty }
                #expect(hosted.probe.baseStates.last == false, "Basis-Stern der Fassung a ist leer")
                let titleFrames = hosted.probe.favoriteFrames.count
                StarSwitch.set(true)
                await settle { hosted.probe.favoriteFrames.count > titleFrames }
                #expect(hosted.probe.favoriteFrames.last?.isFavorite == true, "Titel-Stern wieder gefüllt")
                await hosted.close()
            }
        }
    }

    /// SW-V, Gegenfall: Die Zeile liegt auf der geöffneten Fassung a; der Basis-Stern ist **gefüllt**.
    @Test func swVBasisSternIstGefuelltWennDieGeoeffneteFassungImFavoritLiegt() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let (hosted, _) = try await open(rows: ["a"])
                let base = hosted.probe.baseStarFrames
                StarSwitch.set(false)
                await settle { hosted.probe.baseStarFrames > base }
                await settle { hosted.probe.baseStates.last == true }
                #expect(hosted.probe.baseStates.last == true, "Basis-Stern der Fassung a ist gefüllt")
                await hosted.close()
            }
        }
    }
}

// MARK: - Serienseiten (SW5: dieselben Szenarien wie die Filmseite)

@MainActor extension StarScenarios {
    func scenarioSwitchOffShowsBaseStar() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let titleFrames = rig.recorder.favoriteFrames.count
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                #expect(rig.recorder.baseStarFrames > base, "der Basis-Stern steht ohne weiteren Anlass")
                #expect(rig.recorder.favoriteFrames.count == titleFrames, "kein weiterer Titel-Stern gebaut")
                await settle()
                #expect(rig.pick("b") != nil, "D3: der Fassungsknopf bleibt")
                await rig.close()
            }
        }
    }

    func scenarioSwitchOffMakesOldTitleStarDead() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let stale = rig.recorder.favoriteFrames.count - 1
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                starTap(rig, index: stale)
                await settle()
                #expect(rig.recorder.favoriteTaps == [false], "keine Runde eröffnet")
                #expect(rig.recorder.favoriteOutcomes.isEmpty)
                #expect(try rig.anchors().isEmpty, "keine Zeile")
                await rig.close()
            }
        }
    }

    func scenarioSwitchOnAgainBringsTitleStarBack() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                let titleFrames = rig.recorder.favoriteFrames.count
                StarSwitch.set(true)
                await settle { rig.recorder.favoriteFrames.count > titleFrames }
                #expect(rig.recorder.favoriteFrames.count > titleFrames, "der Titel-Stern ist zurück")
                await rig.close()
            }
        }
    }

    func scenarioSwitchDuringTapRetiresRound() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let holder = TitleFavoriteGateHolder(source: rig.sourceID)
                await starWaitHolder(holder)
                starTap(rig)
                await starWaitQueued(rig)
                #expect(rig.recorder.favoriteTaps == [true])
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                let titleFrames = rig.recorder.favoriteFrames.count
                StarSwitch.set(true)
                await settle { rig.recorder.favoriteFrames.count > titleFrames }
                await holder.finish()
                await starFinished(rig)
                #expect(rig.recorder.favoriteOutcomes == [.rejected(.round)], "die Runde des alten Tipps ist zurückgezogen")
                #expect(try rig.anchors().isEmpty)
                await settle()
                #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "das späte Ergebnis setzt die Anzeige nicht")
                await rig.close()
            }
        }
    }

    func scenarioSwitchKeepsOwnershipAndRemembering() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                let caught = PlaybackMemoHostedTests.Catch()
                rig.watchRemember(caught.seam)
                let press = try await starPlayable(rig)
                press()
                let began = try #require(rig.began())
                await settle { rig.pick("b") != nil }
                let toB = try #require(rig.pick("b"))
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                began(nil)
                #expect(caught.calls.count == 1, "das laufende Merken schreibt wie heute genau einmal")
                toB()
                await settle { rig.shown() == "b" }
                #expect(rig.shown() == "b", "die Fassungswahl vor dem Wechsel gilt weiter: derselbe Einstieg, keine neue Hülle")
                await rig.close()
            }
        }
    }

    func scenarioNoSwitchChangeNoRetire() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let holder = TitleFavoriteGateHolder(source: rig.sourceID)
                await starWaitHolder(holder)
                starTap(rig)
                await starWaitQueued(rig)
                UserDefaults.standard.set("x", forKey: StarSwitch.unrelatedKey)
                StarSwitch.set(true)
                await settle()
                await holder.finish()
                await starFinished(rig)
                #expect(rig.recorder.favoriteOutcomes == [.applied], "kein Wechsel: die Runde bleibt gültig")
                #expect(try rig.anchors() == ["a"])
                await rig.close()
            }
        }
    }

    func scenarioStaleTapAfterOffAndOnOpensNoRound() async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup())
                await starReady(rig)
                await settle()
                let stale = rig.recorder.favoriteFrames.count - 1
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                let titleFrames = rig.recorder.favoriteFrames.count
                StarSwitch.set(true)
                await settle { rig.recorder.favoriteFrames.count > titleFrames }
                starTap(rig, index: stale)
                await settle()
                #expect(rig.recorder.favoriteTaps == [false], "der alte Stern eröffnet keine Runde")
                #expect(rig.recorder.favoriteOutcomes.isEmpty)
                #expect(try rig.anchors().isEmpty)
                await rig.close()
            }
        }
    }

    func scenarioBaseStateFollows(filled: Bool) async throws {
        try await withDebugGate(true) {
            try await StarSwitch.with(true) {
                let rig = try make(StarSetup(rows: [filled ? "a" : "b"]))
                await starReady(rig)
                await settle()
                let base = rig.recorder.baseStarFrames
                StarSwitch.set(false)
                await settle { rig.recorder.baseStarFrames > base }
                await settle { rig.recorder.baseStates.last == filled }
                #expect(rig.recorder.baseStates.last == filled, "Basis-Stern der Fassung a: gefüllt \(filled)")
                await rig.close()
            }
        }
    }
}

@Suite(.serialized) @MainActor struct TitleStarSwitchXtreamHostedTests: SeriesVersionWorld, StarScenarios {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )
    /// Dieselbe Welt wie die Titel-Stern-Tests der Xtream-Seite (keine zweite Aufbau-Kopie).
    func make(_ setup: StarSetup) throws -> StarRig { try TitleFavoriteSeriesHostedTests().make(setup) }

    @Test func sw5_1XtreamSchalterAusZeigtSofortDenBasisStern() async throws { try await scenarioSwitchOffShowsBaseStar() }
    @Test func sw5_2XtreamAlterTitelSternSchreibtNachSchalterAusNichts() async throws { try await scenarioSwitchOffMakesOldTitleStarDead() }
    @Test func sw5_3XtreamSchalterWiederAnBringtDenTitelSternZurueck() async throws { try await scenarioSwitchOnAgainBringsTitleStarBack() }
    @Test func sw5_4XtreamTippUnterwegsDannSchalterwechselWirdZurueckgezogen() async throws { try await scenarioSwitchDuringTapRetiresRound() }
    @Test func sw5_6XtreamBesitzBleibtUndLaufendesMerkenSchreibtEinmal() async throws { try await scenarioSwitchKeepsOwnershipAndRemembering() }
    @Test func sw5_8XtreamOhneWechselKeinRetire() async throws { try await scenarioNoSwitchChangeNoRetire() }
    @Test func sw5_2bXtreamAlterTippNachAusUndAnEroeffnetKeineRunde() async throws { try await scenarioStaleTapAfterOffAndOnOpensNoRound() }
    @Test func sw5_VXtreamBasisSternLeerBeiAndererFassung() async throws { try await scenarioBaseStateFollows(filled: false) }
    @Test func sw5_VXtreamBasisSternGefuelltBeiGeoeffneterFassung() async throws { try await scenarioBaseStateFollows(filled: true) }
}

@Suite(.serialized) @MainActor struct TitleStarSwitchM3UHostedTests: M3UVersionWorld, StarScenarios {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )
    /// Dieselbe Welt wie die Titel-Stern-Tests der M3U-Seite (keine zweite Aufbau-Kopie).
    func make(_ setup: StarSetup) throws -> StarRig { try TitleFavoriteM3UHostedTests().make(setup) }

    @Test func sw5_1M3USchalterAusZeigtSofortDenBasisStern() async throws { try await scenarioSwitchOffShowsBaseStar() }
    @Test func sw5_2M3UAlterTitelSternSchreibtNachSchalterAusNichts() async throws { try await scenarioSwitchOffMakesOldTitleStarDead() }
    @Test func sw5_3M3USchalterWiederAnBringtDenTitelSternZurueck() async throws { try await scenarioSwitchOnAgainBringsTitleStarBack() }
    @Test func sw5_4M3UTippUnterwegsDannSchalterwechselWirdZurueckgezogen() async throws { try await scenarioSwitchDuringTapRetiresRound() }
    @Test func sw5_6M3UBesitzBleibtUndLaufendesMerkenSchreibtEinmal() async throws { try await scenarioSwitchKeepsOwnershipAndRemembering() }
    @Test func sw5_8M3UOhneWechselKeinRetire() async throws { try await scenarioNoSwitchChangeNoRetire() }
    @Test func sw5_2bM3UAlterTippNachAusUndAnEroeffnetKeineRunde() async throws { try await scenarioStaleTapAfterOffAndOnOpensNoRound() }
    @Test func sw5_VM3UBasisSternLeerBeiAndererFassung() async throws { try await scenarioBaseStateFollows(filled: false) }
    @Test func sw5_VM3UBasisSternGefuelltBeiGeoeffneterFassung() async throws { try await scenarioBaseStateFollows(filled: true) }
}
#endif
