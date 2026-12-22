import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die Welt der gehosteten Titel-Stern-Tests der Serienseiten** (B-908 P5b-3b, Plan §29.23.5): die echte Hülle mit der echten
/// Xtream- beziehungsweise M3U-Seite, ein erfundener Katalog („Serie a“, „Serie b“ …) im Speicher, ein Deck mit der **Generation
/// und Kennung dieses Katalogs** (das Repository liest das Deck frisch und vergleicht beides). Alle Titel und Kennungen sind
/// erfunden. TF-H7 läuft an der Xtream-Seite, TF-H8 an der M3U-Seite; beide Seiten teilen dieselben Szenarien (`StarScenarios`).
enum TitleFavoriteSeriesHosted {
    static let generation = UUID()
    /// Die Kennung des Decks (Xtream) beziehungsweise der Verzeichniszeilen (M3U) im Speicher.
    static let streamKey = "t:603"
    static let directoryKey = "n:titel|1999"
    /// Eine Kennung, die die Seite behauptet, das Deck aber nicht trägt (TF-H7.1c, TF-H8.1c).
    static let claimedKey = "t:behauptet"
}

/// Eine Darstellungsvariante der Bildbelege.
struct StarShotVariant { let name: String; let dark: Bool; let size: DynamicTypeSize }

/// Was ein Szenario von der Seite braucht, unabhängig von Xtream oder M3U.
struct StarSetup {
    var ids = ["a", "b"]
    var rows: [String] = []
    var model: ParentalControlModel?
    var size: DynamicTypeSize = .large
    var dark = false
    var attachScene = false
}

@MainActor struct StarRig: HostedWindowOwner {
    var retainedUntilTeardown: [AnyObject] { [container] }
    let recorder: TitleFavoriteRecorder
    let window: UIWindow
    let container: ModelContainer
    let sourceID: UUID
    let model: ParentalControlModel
    let deckKey: String
    let readCalls: () -> Int
    let holdNextRead: (Int) -> Void
    let releaseRead: () -> Void
    /// Der Weg der jüngsten Darstellung auf die Fassung `id` (gebunden an die Darstellung von jetzt); `nil` ohne Darstellung.
    let pick: (String) -> (() -> Void)?
    let shown: () -> String?
    /// Öffnet die Hülle für einen anderen Einstieg (Navigationsstand des Hosts).
    let swapEntry: (String) -> Void
    /// Der Weg „Neuladen“ der jüngsten Seite; `nil`, wenn die Seite keinen anbietet (dann ist das Szenario ungültig).
    let reload: () -> (() -> Void)?
    /// Wie viele Ladeläufe der Folgenliste begonnen haben (Prüfnaht beziehungsweise Zähler des Ladeskripts); Neuladen zählt einen mehr.
    let loadCalls: () -> Int
    /// Schaltet die Seite auf „Starts nur aufzeichnen“ und fängt das Merken der Fassung ab (S-M1).
    let watchRemember: (@escaping VersionRemember) -> Void
    /// Der Abspielen-Knopf der jüngsten Seite, sobald ein Druck einen Start ergibt (Seite geladen, Hauptknopf mit Folge); sonst `nil`.
    /// Die Seite meldet ihren Knopf schon während des Ladens, ein Druck dann geht still ins Leere (B-988).
    let playButton: () -> (() -> Void)?
    /// Der Rückruf „Wiedergabe begonnen“ des jüngsten Starts (wie ihn der Player riefe).
    let began: () -> ((PlayableItem?) -> Void)?

    /// Anker aller Favoritenzeilen: Stream-Kennung beziehungsweise Serienschlüssel, sortiert.
    func anchors() throws -> [String] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).map { $0.seriesKey ?? $0.channelStreamID }.sorted()
    }

    func titleKeys() throws -> [String] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).map { $0.titleKey ?? "" }
    }
}

@MainActor protocol StarScenarios: DetailVersionWorld {
    func make(_ setup: StarSetup) throws -> StarRig
}

@MainActor extension StarScenarios {
    /// Löst den Tipp des Sterns `index` (Vorgabe: jüngster) aus, **innerhalb** des echten Schreib-Gates (C4).
    func starTap(_ rig: StarRig, index: Int? = nil) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let frame = index.map { rig.recorder.favoriteFrames[$0] } ?? rig.recorder.favoriteFrames.last
            frame?.tap()
        }
    }

    func starReady(_ rig: StarRig) async { await settle { rig.recorder.favoriteFrames.last != nil } }

    /// Wartet auf einen startbereiten Abspielen-Knopf, höchstens 12 s wie `settleLong`: Unter Last lädt die Seite länger als
    /// die 3 s von `settle` (B-988).
    func starPlayable(_ rig: StarRig) async throws -> () -> Void {
        for _ in 0..<240 {
            if let press = rig.playButton() { return press }
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
        return try #require(rig.playButton(), "die Seite ist geladen und hat einen Hauptknopf")
    }
    func starFinished(_ rig: StarRig, outcomes: Int = 1) async { await settle { rig.recorder.favoriteOutcomes.count >= outcomes } }

    func starWaitQueued(_ rig: StarRig) async {
        for _ in 0..<200 {
            if await SourceWriteGate.syncedUserData.state(sourceID: rig.sourceID).waiting > 0 { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func starWaitHolder(_ holder: TitleFavoriteGateHolder) async {
        for _ in 0..<200 where !holder.isHeld { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Das Fensterbild als PNG, nur mit gesetztem Verzeichnis in der Umgebung (`TFHS_RESULT_DIR`).
    /// Die Wartezeit für ein ruhiges Bild (0,8 s) liegt hinter der Prüfung des Verzeichnisses: Ohne Bild wartet der Test nicht.
    func starShot(_ rig: StarRig, name: String) async {
        guard let directory = ProcessInfo.processInfo.environment["TFHS_RESULT_DIR"], !directory.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(800))
        rig.window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: rig.window.bounds, format: format).image { _ in
            rig.window.drawHierarchy(in: rig.window.bounds, afterScreenUpdates: true)
        }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    // MARK: Anzeige

    func scenarioFilledViaOtherVersion() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(rows: ["b"]))
            await starReady(rig)
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true, "die Zeile liegt auf Fassung b, die Seite zeigt a")
            await rig.close()
        }
    }

    func scenarioLockedVersionDoesNotFill() async throws {
        try await withDebugGate(true) {
            // Fassung b ist gesperrt: Sie fehlt im freien Deck; die Zeile auf b ist dort kein Mitglied.
            let rig = try make(StarSetup(ids: ["a", "c"], rows: ["b"]))
            await starReady(rig)
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "die Zeile liegt auf einer gesperrten Fassung")
            await rig.close()
        }
    }

    // MARK: Absicht

    func scenarioTapWithMemberRemovesTitle() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(rows: ["b"]))
            await starReady(rig)
            starTap(rig)
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "Absicht aus den Mitgliedern von jetzt: entfernen")
            #expect(try rig.anchors().isEmpty)
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == false }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false)
            await rig.close()
        }
    }

    func scenarioTapWithoutMemberSetsOriginWithDeckKey() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            starTap(rig)
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rig.anchors() == ["a"])
            #expect(try rig.titleKeys() == [rig.deckKey], "die Zeile trägt die Kennung des Decks, nicht die der Seite")
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            await rig.close()
        }
    }

    // MARK: Fassungswechsel

    func scenarioTapThenSwitchWritesNothing() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            let toB = try #require(rig.pick("b"))
            toB()
            await settle { rig.shown() == "b" }
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.rejected(.round)])
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    func scenarioABAKeepsOldTapRetired() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            let toB = try #require(rig.pick("b"))
            toB()
            await settle { rig.shown() == "b" }
            let toA = try #require(rig.pick("a"))
            toA()
            await settle { rig.shown() == "a" }
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.rejected(.round)], "auch auf der Ausgangsfassung bleibt der alte Tipp entwertet")
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    func scenarioStaleActionInSameTurnAfterSwitch() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let staleA = rig.recorder.favoriteFrames.count - 1
            let toB = try #require(rig.pick("b"))
            toB()
            starTap(rig, index: staleA) // derselbe Zug: SwiftUI hat die Seite noch nicht ersetzt
            #expect(rig.recorder.favoriteTaps == [false], "kein Ticket, keine Runde aus dem alten Besuch")
            await settle { rig.shown() == "b" }
            await settle()
            #expect(rig.recorder.favoriteOutcomes.isEmpty)
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    func scenarioStaleActionDoesNotDisplaceLiveTap() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let staleA = rig.recorder.favoriteFrames.count - 1
            let toB = try #require(rig.pick("b"))
            toB()
            await settle { rig.shown() == "b" }
            let toA = try #require(rig.pick("a"))
            let framesOnB = rig.recorder.favoriteFrames.count
            toA()
            await settle { rig.shown() == "a" }
            await settle { rig.recorder.favoriteFrames.count > framesOnB }
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            starTap(rig, index: staleA)
            #expect(rig.recorder.favoriteTaps == [true, false], "der lebende Tipp gilt, der alte lehnt am Tipp ab")
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "die Runde des lebenden Tipps blieb die jüngste")
            #expect(try rig.anchors() == ["a"])
            await rig.close()
        }
    }

    // MARK: Einstieg ersetzt (D2)

    /// Aktion auf A festhalten, B über einen zweiten Einstieg öffnen und bestätigen, dann die alte Aktion auslösen.
    func scenarioReplacedEntryOpensNoRound() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let staleA = rig.recorder.favoriteFrames.count - 1
            let before = rig.recorder.favoriteFrames.count
            rig.swapEntry("b")
            await settle { rig.shown() == "b" }
            await settle { rig.recorder.favoriteFrames.count > before }
            starTap(rig, index: staleA)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "die ersetzte Hülle eröffnet keine Runde")
            #expect(rig.recorder.favoriteOutcomes.isEmpty)
            #expect(try rig.anchors().isEmpty, "keine Zeile")
            // Der neue Einstieg arbeitet weiter.
            starTap(rig)
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rig.anchors() == ["b"])
            await rig.close()
        }
    }

    /// Gegenprobe: Ein vor dem Wechsel erteilter Tipp auf A schließt nach E2 ab.
    func scenarioGrantedTapCompletesAfterEntryReplaced() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            rig.swapEntry("b")
            await settle { rig.shown() == "b" }
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "kein Fassungswechsel: die Runde bleibt gültig (E2)")
            #expect(try rig.anchors() == ["a"])
            await rig.close()
        }
    }

    /// **Klasse „ersetzte Hülle“:** Ein Tipp auf A wartet vor dem Nutzerdatentor, die Fassungsaktion A→C der
    /// ersten Hülle ist aufbewahrt, der Einstieg wird durch B ersetzt (kein interner Wechsel). Die alte Aktion wechselt nichts und
    /// zieht die Runde des nach E2 gültigen Tipps nicht zurück.
    func scenarioStaleVersionChoiceAfterEntryReplacedKeepsTap() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(ids: ["a", "b", "c"]))
            await starReady(rig)
            let toC = try #require(rig.pick("c")) // gehört der ersten A-Hülle
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            rig.swapEntry("b")
            await settle { rig.shown() == "b" }
            toC()
            await settle()
            #expect(rig.shown() == "b", "die alte Fassungsaktion wechselt nichts")
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "die Runde des erteilten Tipps bleibt gültig (E2)")
            #expect(try rig.anchors() == ["a"])
            await rig.close()
        }
    }

    /// **Dieselbe Klasse, Merken:** Der Rückruf „Wiedergabe begonnen“ der ersetzten Hülle merkt keine Fassung mehr
    /// (Kontrollstart davor: genau ein Merken).
    func scenarioStaleRememberAfterEntryReplacedWritesNothing() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(ids: ["a", "b"]))
            let caught = PlaybackMemoHostedTests.Catch()
            rig.watchRemember(caught.seam)
            let press = try await starPlayable(rig)
            press()
            let first = try #require(rig.began())
            first(nil)
            #expect(caught.calls.count == 1, "Kontrolle: Der erste Beginn merkt die Fassung")
            let pressAgain = try #require(rig.playButton())
            pressAgain()
            let stale = try #require(rig.began())
            rig.swapEntry("b")
            await settle { rig.shown() == "b" }
            stale(nil)
            #expect(caught.calls.count == 1, "die ersetzte Hülle merkt nichts mehr")
            await rig.close()
        }
    }

    // MARK: Schreib-Öffner

    func scenarioWriteGateClosedAndOpenedAgainRejects() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            TitleGroupingReleaseGate.setDebugWriteOverride(false)
            TitleGroupingReleaseGate.setDebugWriteOverride(nil)
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.rejected(.gate)], "die Generation des Öffners wich ab")
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    // MARK: Auswahl

    /// Lese-Tor zu bei arbeitender Hülle: null Leseraufrufe, kein Titel-Stern, der Basis-Stern steht.
    func scenarioReadGateClosedKeepsBaseStar() async throws {
        try await withDebugGate(false) {
            let rig = try make(StarSetup())
            await settle { rig.recorder.baseStarFrames > 0 }
            await settle()
            #expect(rig.readCalls() == 0, "Lese-Tor zu: kein Leseraufruf")
            #expect(rig.recorder.favoriteFrames.isEmpty && rig.recorder.favoriteTaps.isEmpty, "kein Titel-Stern")
            #expect(rig.recorder.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await rig.close()
        }
    }

    func scenarioSingleVersionKeepsBaseStar() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup(ids: ["a"]))
            await settle { rig.readCalls() == 1 }
            await settle()
            #expect(rig.recorder.favoriteFrames.isEmpty, "nur eine freie Fassung: heutiger Stern")
            #expect(rig.recorder.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await rig.close()
        }
    }

    func scenarioClosedSelectionGateKeepsBaseStar() async throws {
        try await withDebugGate(true, write: false) {
            let rig = try make(StarSetup())
            rig.recorder.titleStarGate = { TitleGroupingReleaseGate.snapshot.isOpen }
            // Erst die tatsächlich angebotene Fassungswahl abwarten: sonst bestünde die Prüfung auch ohne Deck.
            await settle { rig.pick("b") != nil }
            await settle()
            #expect(rig.pick("b") != nil, "die Fassungswahl steht")
            #expect(rig.recorder.favoriteFrames.isEmpty, "Build-Gate zu: kein Titel-Stern gebaut")
            #expect(rig.recorder.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await rig.close()
        }
    }

    func scenarioUserSwitchOffKeepsBaseStar() async throws {
        try await withDebugGate(true) {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            // Die Betriebsart der Hülle ist an (Fassungswahl arbeitet); nur der Nutzerschalter der Stern-Auswahl ist aus.
            let rig = try make(StarSetup())
            await settle { rig.pick("b") != nil }
            await settle()
            #expect(rig.pick("b") != nil, "die Fassungswahl steht")
            #expect(rig.recorder.favoriteFrames.isEmpty, "Schalter aus: kein Titel-Stern gebaut")
            #expect(rig.recorder.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await rig.close()
        }
    }

    /// Deck entwertet, während der Titel-Stern steht: Der Basis-Stern steht (und die alte Titel-Aktion lehnt ab); nach dem
    /// neuen Deck steht wieder der Titel-Stern.
    func scenarioInvalidatedDeckFallsBackThenRecovers() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let rig = try make(StarSetup(model: model))
            await starReady(rig)
            let titleFrames = rig.recorder.favoriteFrames.count
            let baseBefore = rig.recorder.baseStarFrames
            let staleTitle = titleFrames - 1
            rig.holdNextRead(1)
            model.noteCatalogChanged()
            await settle { rig.recorder.baseStarFrames > baseBefore }
            #expect(rig.recorder.baseStarFrames > baseBefore, "ohne Deck von jetzt steht der Basis-Stern")
            // Gegenrichtung Titel → Basis (D6): Die alte Titel-Aktion lehnt am Tipp ab und schreibt nichts.
            starTap(rig, index: staleTitle)
            #expect(rig.recorder.favoriteTaps == [false])
            rig.releaseRead()
            await settle { rig.recorder.favoriteFrames.count > titleFrames }
            #expect(rig.recorder.favoriteFrames.count > titleFrames, "mit dem neuen Deck steht wieder der Titel-Stern")
            #expect(rig.recorder.favoriteOutcomes.isEmpty)
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    // MARK: Veraltete Darstellung

    func scenarioStalePresentationWritesNothing() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let rig = try make(StarSetup(model: model))
            await starReady(rig)
            let stale = rig.recorder.favoriteFrames.count - 1
            let calls = rig.readCalls()
            model.noteCatalogChanged()
            await settle { rig.readCalls() > calls && rig.recorder.favoriteFrames.count > stale + 1 }
            starTap(rig, index: stale)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "Prüfung am Tipp (S-S1) lehnt ab")
            #expect(rig.recorder.favoriteOutcomes.isEmpty)
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    // MARK: Ladelauf

    /// Neuladen der Folgenliste bei wartendem Tipp: Der Tipp wird angewendet, der Anker ist die Serie.
    func scenarioReloadDuringWaitingTapApplies() async throws {
        try await withDebugGate(true) {
            let rig = try make(StarSetup())
            await starReady(rig)
            await settle { rig.loadCalls() >= 1 } // der erste Ladelauf steht, sonst zählte er als „zusätzlicher“
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            let reloadAction = rig.reload()
            let reload = try #require(reloadAction, "die Seite bietet Neuladen an")
            let before = rig.loadCalls()
            reload()
            await settle { rig.loadCalls() > before } // der zusätzliche Ladelauf ist gestartet, bevor das Tor frei wird
            #expect(rig.loadCalls() > before, "Neuladen hat den Folgen-Loader zusätzlich gestartet")
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "Ladelauf, Staffel und Folge gehören nicht zur Identität")
            #expect(try rig.anchors() == ["a"], "der Anker ist die Serie")
            await rig.close()
        }
    }

    // MARK: Hintergrund

    func scenarioBackgroundWithoutLockChangeCompletes() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let rig = try make(StarSetup(model: model))
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            model.appEnteredBackground()
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.applied], "kein Sperrstand ändert sich")
            #expect(try rig.anchors() == ["a"])
            await rig.close()
        }
    }

    func scenarioUnlockedChangeBeforeRegistrationRejects() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            let pin = try #require(ParentalPIN("1234"))
            #expect(await model.verify(pin) == .verified)
            let rig = try make(StarSetup(model: model))
            await starReady(rig)
            let holder = TitleFavoriteGateHolder(source: rig.sourceID)
            await starWaitHolder(holder)
            starTap(rig)
            await starWaitQueued(rig)
            let before = model.snapshotBox.reading.revision
            model.appEnteredBackground()
            #expect(model.snapshotBox.reading.revision == before + 1, "offene Sitzung: der Hintergrund sperrt")
            await holder.finish()
            await starFinished(rig)
            #expect(rig.recorder.favoriteOutcomes == [.rejected(.lockChanged)])
            #expect(try rig.anchors().isEmpty)
            await rig.close()
        }
    }

    // MARK: Bildbelege (E9)

    func scenarioScreenshots(prefix: String) async throws {
        try await withDebugGate(true) {
            let variants = [
                StarShotVariant(name: "hell", dark: false, size: .large), StarShotVariant(name: "dunkel", dark: true, size: .large),
                StarShotVariant(name: "gross", dark: false, size: .accessibility5)
            ]
            for variant in variants {
                for filled in [false, true] {
                    let rig = try make(StarSetup(
                        rows: filled ? ["b"] : [], size: variant.size, dark: variant.dark, attachScene: true
                    ))
                    await starReady(rig)
                    #expect(rig.recorder.favoriteFrames.last?.isFavorite == filled)
                    await starShot(rig, name: "\(prefix)-\(filled ? "gefuellt" : "leer")-\(variant.name)")
                    await rig.close()
                }
            }
        }
    }
}
#endif
