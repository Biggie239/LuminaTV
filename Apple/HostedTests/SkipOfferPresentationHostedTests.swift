import Foundation
import Testing
import IPTVModels
import IPTVPlayback
@testable import IPTVPlayer_iOS

/// B-907 PR 4: Abbildung Angebot → Beschriftung und VoiceOver-Text, aktive Zeit, Ansage-Tor und die Katalogschlüssel.
/// Das Fokus- und Layout-Verhalten belegt die Abnahme im Simulator, nicht dieser Test.
@Suite("Überspringen-Knopf — Abbildung und Zählung (B-907)")
struct SkipOfferPresentationHostedTests {

    // MARK: - Abbildung

    @Test("Kein Angebot, kein Knopf")
    func noOfferMeansNoButton() {
        #expect(SkipOfferPresentation(.none) == nil)
    }

    @Test("Intro und Rückblick: sichtbar „Überspringen“, gesprochen mit Abschnitt")
    func skipLabels() throws {
        let intro = try #require(SkipOfferPresentation(.skip(kind: .intro, target: 70)))
        #expect(intro.title == .skip)
        #expect(intro.spokenLabel == .skipIntro)
        #expect(!intro.showsCountdown)

        let recap = try #require(SkipOfferPresentation(.skip(kind: .recap, target: 40)))
        #expect(recap.title == .skip)
        #expect(recap.spokenLabel == .skipRecap)
    }

    @Test("Nächste Folge: mit Zählung zeigt Restsekunden, ohne Zählung nur der Knopf")
    func nextEpisodeLabels() throws {
        let counting = try #require(SkipOfferPresentation(.nextEpisode(countdown: true, postCreditsScene: false)))
        #expect(counting.title == .nextEpisode)
        #expect(counting.spokenLabel == .nextEpisode)
        #expect(counting.showsCountdown)

        // Die Szene nach dem Abspann ändert die Anzeige nicht; sie steuert nur die Sitzung (E3).
        let plain = try #require(SkipOfferPresentation(.nextEpisode(countdown: false, postCreditsScene: true)))
        #expect(plain.title == .nextEpisode)
        #expect(!plain.showsCountdown)
    }

    @Test("Ansage: einmal je Angebot, bei der Zählung mit Restzeit")
    func announcements() throws {
        let bundle = try Self.bundle("de")
        let intro = try #require(SkipOfferPresentation(.skip(kind: .intro, target: 70)))
        #expect(intro.announcement(remaining: 10, in: bundle) == "Intro überspringen")

        let counting = try #require(SkipOfferPresentation(.nextEpisode(countdown: true, postCreditsScene: false)))
        #expect(counting.announcement(remaining: 10, in: bundle) == "Nächste Folge. Startet in 10 Sekunden")
    }

    @Test("Jeder Text steht in beiden Sprachen im Katalog")
    func catalogContainsEveryKey() throws {
        for language in ["de", "en"] {
            let bundle = try Self.bundle(language)
            for text in SkipOfferText.allCases {
                let missing = "‼️\(text.rawValue)"
                let value = bundle.localizedString(forKey: text.rawValue, value: missing, table: nil)
                #expect(value != missing, "\(text) fehlt in \(language)")
            }
        }
        #expect(SkipOfferText.skipIntro.string(in: try Self.bundle("en")) == "Skip intro")
    }

    // MARK: - Zählung

    // Die Tests der Zählung (Sekunden, Pause, Abdeckung, Ticketwechsel, Abbruch) stehen seit #804 in
    // `SkipOfferCountdownHostedTests` und `SkipOfferCountdownStateHostedTests`.

    @Test("Aktive Zeit: Wechsel werden im Moment des Wechsels verbucht, gleicher Zustand ändert nichts")
    func activeTimeBooksAtTheSwitch() {
        var time = SkipOfferActiveTime(startsActive: true, at: .zero)
        time.setActive(true, at: .seconds(1))
        time.setActive(false, at: .milliseconds(1_400))
        #expect(time.elapsed(at: .seconds(9)) == .milliseconds(1_400))
        time.setActive(true, at: .seconds(10))
        #expect(time.elapsed(at: .seconds(11)) == .milliseconds(2_400))
    }

    // MARK: - Ansage

    /// Spielt Folgen von (Ticket, frei?) durch das Tor und liefert die Ansage-Entscheidungen.
    private static func decisions(_ steps: [(ticket: Int, free: Bool)]) -> [Bool] {
        var gate = SkipOfferAnnouncementGate<Int>()
        return steps.map { gate.shouldAnnounce(ticket: $0.ticket, isFree: $0.free) }
    }

    @Test("Ein Angebot unter offener Fläche bleibt still; nach dem Freiwerden genau eine Ansage")
    func announcementWaitsForVisibility() {
        let result = Self.decisions([
            (1, false), (1, false), (1, true),
            // Zweites Freiwerden mit demselben Ticket: nichts mehr.
            (1, true), (1, false), (1, true),
            // Neues Ticket: wieder eine Ansage, auch erst nach dem Freiwerden.
            (2, false), (2, true)
        ])
        #expect(result == [false, false, true, false, false, false, false, true])
    }

    @Test("Ein Angebot bei freier Fläche wird sofort einmal angesagt")
    func announcementWhenAlreadyFree() {
        #expect(Self.decisions([(5, true), (5, true)]) == [true, false])
    }

    private static func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }
}

/// Der Abstand des Knopfs folgt dem gemessenen Bedienblock (reine Rechnung; das Sehen belegt der Simulator).
@Suite("Überspringen-Knopf — Abstand aus der Messung (B-907)")
struct SkipOfferPlacementHostedTests {
    @Test("Über der Oberkante des Blocks plus Luft; höherer Block, größerer Abstand")
    func insetFollowsTheMeasuredCluster() {
        let small = SkipOfferPlacement.inset(containerMaxY: 800, clusterTop: 700, fallback: 1)
        let large = SkipOfferPlacement.inset(containerMaxY: 800, clusterTop: 600, fallback: 1)
        #expect(small == 100 + SkipOfferPlacement.gapAboveCluster)
        #expect(large - small == 100)
    }

    @Test("Ohne Messung gilt der Rückfall, nie unter dem Abstand der ausgeblendeten Bedienung")
    func fallbackAndFloor() {
        #expect(SkipOfferPlacement.inset(containerMaxY: 800, clusterTop: nil, fallback: 123) == 123)
        #expect(SkipOfferPlacement.inset(containerMaxY: 800, clusterTop: .nan, fallback: 123) == 123)
        // Block unterhalb des Containers (z. B. noch nicht gesetzt): Untergrenze greift.
        #expect(SkipOfferPlacement.inset(containerMaxY: 800, clusterTop: 900, fallback: 1)
            == SkipOfferPlacement.hiddenBottomInset)
    }
}

/// Sichtbarkeitsregel bei offener Player-Fläche und die Meldung der Bedienung (B-907).
@Suite("Überspringen-Knopf — offene Fläche (B-907)")
struct SkipOfferSurfaceHostedTests {
    @Test("Eine offene Fläche blendet den Knopf aus und hält die Zählung an")
    func surfaceHidesTheButtonAndHoldsTheCount() {
        #expect(SkipOfferVisibility.isShown(surfaceOpen: false))
        #expect(!SkipOfferVisibility.isShown(surfaceOpen: true))
        #expect(SkipOfferVisibility.countdownAdvances(isPlaying: true, surfaceOpen: false))
        #expect(!SkipOfferVisibility.countdownAdvances(isPlaying: true, surfaceOpen: true))
        #expect(!SkipOfferVisibility.countdownAdvances(isPlaying: false, surfaceOpen: false))
    }

    @Test("Fokus-Ableitung: Bei verdeckter Kapsel kein Fokus frei, capsuleFocus ist none")
    func focusFollowsTheSameStateAsDrawing() {
        // Angebot steht, Fläche verdeckt: nicht frei, kein Kapselfokus, auch wenn der Fokuszustand noch gesetzt ist.
        let covered = SkipOfferVisibility.isFree(present: true, surfaceOpen: true)
        #expect(!covered)
        for countdown in [false, true] {
            #expect(SkipOfferVisibility.capsuleFocus(isFree: covered, focusInCapsule: true, showsCountdown: countdown) == .none)
        }
        // Frei: ein oder zwei Knöpfe, ohne Fokus in der Kapsel none.
        let free = SkipOfferVisibility.isFree(present: true, surfaceOpen: false)
        #expect(free)
        #expect(SkipOfferVisibility.capsuleFocus(isFree: free, focusInCapsule: true, showsCountdown: false) == .single)
        #expect(SkipOfferVisibility.capsuleFocus(isFree: free, focusInCapsule: true, showsCountdown: true) == .multiple)
        #expect(SkipOfferVisibility.capsuleFocus(isFree: free, focusInCapsule: false, showsCountdown: true) == .none)
        // Kein Angebot: nie frei.
        #expect(!SkipOfferVisibility.isFree(present: false, surfaceOpen: false))
        #expect(!SkipOfferVisibility.isFree(present: false, surfaceOpen: true))
    }

    @Test("Fokusgriff bei ausgeblendeter Bedienung: nur bei freier Kapsel und Fokus außerhalb")
    func focusGrabNeedsAFreeCapsule() {
        #expect(SkipOfferVisibility.takesFocusWhenControlsHide(controlsVisible: false, surfaceOpen: false, focusInCapsule: false))
        #expect(!SkipOfferVisibility.takesFocusWhenControlsHide(controlsVisible: false, surfaceOpen: true, focusInCapsule: false))
        #expect(!SkipOfferVisibility.takesFocusWhenControlsHide(controlsVisible: false, surfaceOpen: false, focusInCapsule: true))
        #expect(!SkipOfferVisibility.takesFocusWhenControlsHide(controlsVisible: true, surfaceOpen: false, focusInCapsule: false))
    }

    @Test("Meldungen verschiedener Melder verschmelzen: höchste Oberkante, Fläche offen sobald einer es meldet")
    func metricsMerge() {
        let block = PlayerControlsMetrics(clusterTop: 700)
        let chips = PlayerControlsMetrics(clusterTop: 640)
        let surface = PlayerControlsMetrics(coversVideo: true)
        #expect(block.merged(with: chips).clusterTop == 640)
        #expect(block.merged(with: surface).clusterTop == 700)
        #expect(block.merged(with: surface).coversVideo)
        #expect(!block.merged(with: chips).coversVideo)
        #expect(PlayerControlsMetrics().merged(with: PlayerControlsMetrics()).clusterTop == nil)
    }

    // MARK: - Wurzel-Kommandos (tvOS-Fokusregel R3)

    /// Eine Zeile der Tabelle: Fokus, Richtung, Bedienung sichtbar → erwartetes Kommando.
    fileprivate struct CommandRow: CustomTestStringConvertible {
        let focus: SkipOfferCapsuleFocus
        let direction: SkipOfferRootDirection
        let controlsVisible: Bool
        let expected: SkipOfferRootCommand

        var testDescription: String {
            "\(focus) \(direction) \(controlsVisible ? "sichtbar" : "ausgeblendet") → \(expected)"
        }
    }

    fileprivate static let commandRows: [CommandRow] = [
        // Fokus nicht in der Kapsel: wie bisher.
        CommandRow(focus: .none, direction: .left, controlsVisible: false, expected: .seek(.backward)),
        CommandRow(focus: .none, direction: .right, controlsVisible: false, expected: .seek(.forward)),
        CommandRow(focus: .none, direction: .left, controlsVisible: true, expected: .none),
        CommandRow(focus: .none, direction: .right, controlsVisible: true, expected: .none),
        CommandRow(focus: .none, direction: .up, controlsVisible: false, expected: .none),
        CommandRow(focus: .none, direction: .down, controlsVisible: false, expected: .none),
        CommandRow(focus: .none, direction: .up, controlsVisible: true, expected: .none),
        CommandRow(focus: .none, direction: .down, controlsVisible: true, expected: .none),
        // Einzelknopf: Links/Rechts spulen immer; Hoch/Runter blenden nur ein.
        CommandRow(focus: .single, direction: .left, controlsVisible: false, expected: .seek(.backward)),
        CommandRow(focus: .single, direction: .right, controlsVisible: false, expected: .seek(.forward)),
        CommandRow(focus: .single, direction: .left, controlsVisible: true, expected: .seek(.backward)),
        CommandRow(focus: .single, direction: .right, controlsVisible: true, expected: .seek(.forward)),
        CommandRow(focus: .single, direction: .up, controlsVisible: false, expected: .reveal),
        CommandRow(focus: .single, direction: .down, controlsVisible: false, expected: .reveal),
        CommandRow(focus: .single, direction: .up, controlsVisible: true, expected: .none),
        CommandRow(focus: .single, direction: .down, controlsVisible: true, expected: .none),
        // Kapsel mit zwei Knöpfen: Links/Rechts spulen nie (Fokuswechsel, E1); Hoch/Runter wie beim Einzelknopf.
        CommandRow(focus: .multiple, direction: .left, controlsVisible: false, expected: .none),
        CommandRow(focus: .multiple, direction: .right, controlsVisible: false, expected: .none),
        CommandRow(focus: .multiple, direction: .left, controlsVisible: true, expected: .none),
        CommandRow(focus: .multiple, direction: .right, controlsVisible: true, expected: .none),
        CommandRow(focus: .multiple, direction: .up, controlsVisible: false, expected: .reveal),
        CommandRow(focus: .multiple, direction: .down, controlsVisible: false, expected: .reveal),
        CommandRow(focus: .multiple, direction: .up, controlsVisible: true, expected: .none),
        CommandRow(focus: .multiple, direction: .down, controlsVisible: true, expected: .none)
    ]

    @Test("Wurzel-Kommandos: jede Zeile der Tabelle", arguments: commandRows)
    fileprivate func rootCommandTable(_ row: CommandRow) {
        #expect(
            SkipOfferRootCommandPolicy.command(
                for: row.direction, capsuleFocus: row.focus, controlsVisible: row.controlsVisible
            ) == row.expected
        )
    }

    @Test("Die Tabelle deckt alle 24 Kombinationen genau einmal ab")
    func rootCommandTableIsComplete() {
        let focuses: [SkipOfferCapsuleFocus] = [.none, .single, .multiple]
        let directions: [SkipOfferRootDirection] = [.left, .right, .up, .down]
        var keys = Set<String>()
        for row in Self.commandRows { keys.insert("\(row.focus)-\(row.direction)-\(row.controlsVisible)") }
        #expect(Self.commandRows.count == focuses.count * directions.count * 2)
        #expect(keys.count == Self.commandRows.count)
    }
}
