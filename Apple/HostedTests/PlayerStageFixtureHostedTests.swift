import Testing
@testable import IPTVPlayer_iOS

/// B-898 R9-1: Der Prüfstand der Player-Zustände reagiert nur auf seine Startargumente (nie auf `UserDefaults`), kennt
/// feste Vorgaben und wählt nichts bei ungültiger Eingabe. In Release gibt es ihn nicht (`#if DEBUG`).
@Suite
struct PlayerStageFixtureHostedTests {
    @Test(arguments: [
        [String](),
        ["-UITestPlayerStage"],
        ["-UITestPlayerStage", "unbekannt"],
        ["UITestPlayerStage", "film"],
        ["film", "-UITestPlayerStage"],
        ["-UITestPlayerImage", "white"]
    ])
    func invalidOrMissingArgumentSelectsNothing(arguments: [String]) {
        #expect(PlayerStageFixture.requested(in: ["/app"] + arguments) == nil)
    }

    @Test("Zustand allein: Testbild Verlauf, App-Modus System")
    func defaults() {
        let configuration = PlayerStageFixture.requested(in: ["/app", "-UITestPlayerStage", "fehler"])
        #expect(configuration == .init(state: .fehler, backdrop: .gradient, appMode: nil))
    }

    @Test("Testbild und App-Modus werden gelesen, ungültige Werte fallen auf die Vorgabe")
    func options() {
        let both = PlayerStageFixture.requested(
            in: ["/app", "-UITestPlayerStage", "film", "-UITestPlayerImage", "white", "-UITestPlayerAppMode", "light"]
        )
        #expect(both == .init(state: .film, backdrop: .white, appMode: .light))
        let invalid = PlayerStageFixture.requested(
            in: ["/app", "-UITestPlayerStage", "film", "-UITestPlayerImage", "rot", "-UITestPlayerAppMode", "hell"]
        )
        #expect(invalid == .init(state: .film, backdrop: .gradient, appMode: nil))
    }

    @Test("Jeder Zustand ist über sein Startargument erreichbar und genau einmal benannt")
    func everyStateIsReachable() {
        let names = PlayerStageFixture.State.allCases.map(\.rawValue)
        #expect(Set(names).count == names.count)
        for state in PlayerStageFixture.State.allCases {
            #expect(PlayerStageFixture.requested(in: ["/app", "-UITestPlayerStage", state.rawValue])?.state == state)
        }
    }

    @Test("iPhone und iPad (R9-7): die zwei Markierungs-Zustände sind Zustände nur dort")
    func markStatesBelongToThePhone() {
        let phone = PlayerStageFixture.State.allCases.filter(\.isPhoneOnly)
        #expect(phone.contains(.serieMarken) && phone.contains(.serieMarkenKurz))
        #expect(!PlayerStageFixture.State.serieMarken.isTVOnly && !PlayerStageFixture.State.serieMarkenKurz.isTVOnly)
        // Der Prüfstand baut sie über den echten Bauweg: drei Arten bzw. Intro und Abspann, kurzes Intro nicht leer.
        #expect(PlayerStageMarks.normal.marks.map(\.kind) == [.recap, .intro, .outro])
        #expect(PlayerStageMarks.short.marks.map(\.kind) == [.intro, .outro])
    }

    @Test("Die drei Dialog-Zustände haben eine Kettenprobe, kein anderer Zustand")
    func dialogProbeCoversExactlyTheDialogStates() {
        let dialogs = PlayerStageFixture.State.allCases.filter { PlayerStageDialogProbe.Kind($0) != nil }
        #expect(Set(dialogs) == [.dialogDownload, .dialogGeraet, .dialogVerdraengt])
    }

    @Test("Apple TV (R9-4, R9-5, R9-7): neun Zustände nur dort, keiner zugleich iPhone-Zustand oder Dialog")
    func tvStatesAreSeparate() {
        let tv = PlayerStageFixture.State.allCases.filter(\.isTVOnly)
        #expect(
            Set(tv) == [.tvFilm, .tvFilmOhneDauer, .tvLive, .tvZapKarte, .tvBlattSpuren, .tvBlattInfo, .tvRadio, .tvSerieMarken, .tvSerieMarkenKurz]
        )
        for state in PlayerStageFixture.State.allCases {
            let groups = [state.isPhoneOnly, state.isTVOnly, PlayerStageDialogProbe.Kind(state) != nil].filter { $0 }
            #expect(groups.count <= 1, "\(state) gehört zu mehr als einer Gruppe")
        }
        let configuration = PlayerStageFixture.requested(
            in: ["/app", "-UITestPlayerStage", "tvFilmOhneDauer", "-UITestPlayerImage", "black"]
        )
        #expect(configuration == .init(state: .tvFilmOhneDauer, backdrop: .black, appMode: nil))
    }
}

#if DEBUG
import SwiftUI
import UIKit
import IPTVDesignSystem
import IPTVPlayback
import IPTVPlayerSession

/// B-898 R9-2 (Plan R9 §7.3): Messtest der Bedienung auf iPhone und iPad. Die **echte** Ansicht `PhonePlayerOverlay`
/// mit erfundenen Werten, ohne Engine, Sitzung, Netz und Wartezeit: gemessen werden die Rahmen und gemeldeten Texte der
/// markierten Elemente nach dem Auslegen (nur Hauptschleifen-Durchläufe, kein `Task.sleep`).
///
/// Geprüft: Rand aus der gemessenen Breite (519 / 520 / 521 und die Zielgeräte), Kopfzeile und unterer Block auf der
/// Randlinie, runde Knöpfe 44, Mittelgruppe 56 / 80 / 56 mittig mit Abstand 48; **Größenwechsel an einem einzigen
/// Overlay** mit und ohne offenes Blatt; bei Schriftstufe AX5 die tatsächliche Titelspalte, die gewählte Pillen-Stufe,
/// die VoiceOver-Namen der Pillen und die Erreichbarkeit von „Schließen“.
@Suite @MainActor struct PhonePlayerChromeMeasureHostedTests {
    /// Eine Bühne: **ein** Host, **ein** Fenster. `resize(to:)` ändert nur die Fenstergröße — dieselbe Ansicht rechnet neu.
    final class Sink {
        var frames: [String: CGRect] = [:]
        var texts: [String: String] = [:]
    }

    @MainActor final class Stage {
        let sink: Sink
        var frames: [String: CGRect] { sink.frames }
        var texts: [String: String] { sink.texts }
        let window: UIWindow
        let host: UIHostingController<AnyView>

        init(root: some View, sink: Sink, size: CGSize) throws {
            self.sink = sink
            host = UIHostingController(rootView: AnyView(
                root
                    .coordinateSpace(.named(DesignMeasure.space))
                    .ignoresSafeArea()
            ))
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "keine Fenster-Szene im Test-Host"
            )
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
            window.makeKeyAndVisible()
        }

        var pixel: CGFloat { 1 / window.screen.scale }

        func settle(requiring key: String = "player.close") async {
            var previous: [String: CGRect] = [:]
            var stable = 0
            for _ in 0..<80 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                await Task.yield()
                stable = (frames == previous && frames[key] != nil) ? stable + 1 : 0
                previous = frames
                if stable >= 3 { break }
            }
        }

        func resize(to size: CGSize) async {
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            await settle()
        }

        func close() { window.isHidden = true }
    }

    enum Content {
        case film
        /// Live mit allen drei Pillen: Archiv („Von vorn“ bzw. „Zurück zu Live“), „Sender“, „Wiedergabe“.
        case live(ArchiveControlsState.Mode?)
    }

    final class ScrubHolder {
        var value: TimeInterval = 35_999
        var binding: Binding<TimeInterval> { Binding(get: { self.value }, set: { self.value = $0 }) }
    }

    func overlay(
        _ content: Content, scrub: Binding<TimeInterval>, sheetOpen: Bool, channelListOpen: Bool = false, infoOpen: Bool = false,
        title: String = "Testfilm mit einem recht langen Titel"
    ) -> PhonePlayerOverlay {
        let isFilm: Bool
        var mode: ArchiveControlsState.Mode?
        switch content {
        case .film: isFilm = true
        case .live(let archiveMode): isFilm = false; mode = archiveMode
        }
        let start = Date().addingTimeInterval(-25 * 60)
        let archive = mode.map {
            ArchiveControlsState(
                mode: $0, programmeTitle: "Testsendung", programmeStart: start, programmeEnd: start.addingTimeInterval(45 * 60)
            )
        }
        let isShifted = mode == .timeShifted
        return PhonePlayerOverlay(
            title: title, categoryLabel: isFilm ? "Film" : nil, isLive: !isFilm,
            time: isFilm ? PlaybackTime(position: 35_999, duration: 35_999 + 35_999)
                : (isShifted ? PlaybackTime(position: 754, duration: 45 * 60) : nil),
            playbackState: .paused, gravity: .fit,
            isTrackSheetOpen: sheetOpen, isChannelListOpen: channelListOpen, isProgrammeInfoOpen: infoOpen,
            onOpenProgrammeInfo: nil, zapController: nil, liveEPGStore: nil, liveLookup: nil,
            liveLogoURLFallback: nil, liveEPGIconFallback: nil, posterURL: nil,
            onDismiss: {}, onTogglePlayback: {}, onSkipBackward: {}, onSkipForward: {}, onGravityCycle: {},
            scrubBinding: scrub, onScrubEditingChanged: { _ in }, onScrubBeganAt: { _ in },
            onScrubMovedTo: { _ in }, onScrubDragEnded: {},
            onOpenTrackSheet: {}, onOpenChannelList: isFilm ? nil : {},
            archive: archive, onStartFromBeginning: isFilm ? nil : {}, onReturnToLive: isFilm ? nil : {}
        )
    }

    private func makeStage(
        _ content: Content, size: CGSize, type: DynamicTypeSize = .large, compactHeight: Bool = false, sheetOpen: Bool = false,
        title: String = "Testfilm mit einem recht langen Titel"
    ) async throws -> Stage {
        let holder = ScrubHolder()
        let sink = Sink()
        let root = ZStack {
            Color.black
            overlay(content, scrub: holder.binding, sheetOpen: sheetOpen, title: title)
        }
        .environment(\.dynamicTypeSize, type)
        .environment(\.verticalSizeClass, compactHeight ? .compact : .regular)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .onPreferenceChange(DesignTextKey.self) { sink.texts = $0 }
        let stage = try Stage(root: root, sink: sink, size: size)
        await stage.settle()
        return stage
    }

    func frame(_ stage: Stage, _ key: String) throws -> CGRect {
        try #require(stage.frames[key], "Marke \(key) fehlt: \(stage.frames.keys.sorted())")
    }

    /// Der Rest des Markennamens hinter `prefix` (Messnaht in `playerPill` und `pillRow`); `nil`, wenn keiner da ist.
    private func suffix(_ stage: Stage, _ prefix: String) -> String? {
        let hits = stage.frames.keys.filter { $0.hasPrefix(prefix) }
        return hits.count == 1 ? String(hits[0].dropFirst(prefix.count)) : nil
    }

    func near(_ a: CGFloat, _ b: CGFloat, _ stage: Stage) -> Bool { abs(a - b) <= stage.pixel * 1.5 }

    /// Rolle „Zeilentitel“ wächst mit `.headline`: dieselbe Rechnung wie `@ScaledMetric(relativeTo: .headline)`.
    private func scaledHeadline(_ base: CGFloat, _ category: UIContentSizeCategory) -> CGFloat {
        UIFontMetrics(forTextStyle: .headline).scaledValue(
            for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
    }

    // MARK: - Randlinie und Knopfgrößen

    nonisolated static let sizes: [CGSize] = [
        CGSize(width: 375, height: 667), CGSize(width: 393, height: 852), CGSize(width: 852, height: 393),
        CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820),
        CGSize(width: 519, height: 800), CGSize(width: 520, height: 800), CGSize(width: 521, height: 800)
    ]

    @Test("Rand, Kopfzeile, unterer Block und Mittelgruppe auf den Zielbreiten", arguments: sizes)
    func edgeLineAndButtonSizes(size: CGSize) async throws {
        let shot = try await makeStage(.film, size: size, compactHeight: size.height < size.width && size.width < 900)
        defer { shot.close() }
        let chrome = PlayerChromeMetrics(windowWidth: size.width)
        let margin = chrome.margin
        let close = try frame(shot, "player.close")
        let gravity = try frame(shot, "player.gravity")
        let bottom = try frame(shot, "player.bottom")
        // Randlinie: links Schließen und unterer Block, rechts Bildformat; oben/unten 24.
        #expect(near(close.minX, margin, shot), "links \(close.minX) ≠ \(margin) bei \(size.width)")
        #expect(near(bottom.minX, margin, shot), "unterer Block links \(bottom.minX) ≠ \(margin)")
        #expect(near(gravity.maxX, size.width - margin, shot), "rechts \(gravity.maxX) ≠ \(size.width - margin)")
        #expect(near(close.minY, chrome.verticalEdge, shot))
        #expect(near(bottom.maxY, size.height - chrome.verticalEdge, shot), "unten \(bottom.maxY)")
        // Runde Knöpfe 44.
        for button in [close, gravity] {
            #expect(near(button.width, 44, shot) && near(button.height, 44, shot), "Knopf \(button)")
        }
        // Mittelgruppe 56 / 80 / 56, Abstand 48, mittig.
        let back = try frame(shot, "player.skipBack")
        let play = try frame(shot, "player.play")
        let forward = try frame(shot, "player.skipForward")
        #expect(near(back.width, 56, shot) && near(back.height, 56, shot))
        #expect(near(play.width, 80, shot) && near(play.height, 80, shot))
        #expect(near(forward.width, 56, shot) && near(forward.height, 56, shot))
        #expect(near(play.minX - back.maxX, 48, shot) && near(forward.minX - play.maxX, 48, shot))
        #expect(near(play.midX, size.width / 2, shot), "Mitte \(play.midX)")
    }

    @Test("Rasterumschaltung: 519 → 20, 520 und 521 → 32")
    func gridSwitchAround520() {
        #expect(PlayerChromeMetrics(windowWidth: 519).margin == 20)
        #expect(PlayerChromeMetrics(windowWidth: 520).margin == 32)
        #expect(PlayerChromeMetrics(windowWidth: 521).margin == 32)
    }

    // MARK: - Größenwechsel an einem Overlay (iPad-Fenster), mit und ohne offenes Blatt

    /// Ein und dasselbe Overlay (ein Host, ein Fenster) wird über die Schwellen 519 / 520 / 521 (Rand 20 ↔ 32) und
    /// 579 / 580 (Platz neben dem Blatt: 580 − 32 − 340 − 48 = 160) in beide Richtungen geführt. Je Schritt: Rand,
    /// rechter Einzug und Sichtbarkeit des unteren Blocks. Der Film-Block füllt seine Zeile (Abstandhalter, Spulleiste),
    /// deshalb ist sein rechter Rand der Einzug.
    @Test("Größenwechsel an einem Overlay: Rand, Einzug und Sichtbarkeit des Info-Blocks folgen der Breite", arguments: [true, false])
    func windowResizeOnOneOverlay(sheetOpen: Bool) async throws {
        let stage = try await makeStage(.film, size: CGSize(width: 600, height: 820), sheetOpen: sheetOpen)
        defer { stage.close() }
        let widths: [CGFloat] = [600, 580, 579, 521, 520, 519, 520, 521, 579, 580, 700, 580, 579, 1180, 519, 600]
        var sawVisible = false
        var sawHidden = false
        for (step, width) in widths.enumerated() {
            if step > 0 { await stage.resize(to: CGSize(width: width, height: 820)) }
            let chrome = PlayerChromeMetrics(windowWidth: width)
            let margin = chrome.margin
            let fits = chrome.infoBlockFitsBesideSheet
            let hidden = sheetOpen && !fits
            let close = try frame(stage, "player.close")
            let gravity = try frame(stage, "player.gravity")
            let bottom = try frame(stage, "player.bottom")
            let label = "Schritt \(step), Breite \(width), Blatt \(sheetOpen)"
            #expect(near(close.minX, margin, stage), "\(label): Schließen \(close.minX) ≠ Rand \(margin)")
            #expect(near(gravity.maxX, width - margin, stage), "\(label): Bildformat \(gravity.maxX)")
            #expect(near(bottom.minX, margin, stage), "\(label): Block links \(bottom.minX) ≠ Rand \(margin)")
            let trailing = sheetOpen && fits ? PlayerChromeMetrics.sheetWidth + PlayerChromeMetrics.sheetGap : margin
            #expect(near(bottom.maxX, width - trailing, stage), "\(label): Block rechts \(bottom.maxX) ≠ \(width - trailing)")
            #expect(stage.texts["player.infoBlock"] == (hidden ? "verborgen" : "sichtbar"), "\(label): Sichtbarkeit \(stage.texts["player.infoBlock"] ?? "–")")
            if sheetOpen { if hidden { sawHidden = true } else { sawVisible = true } }
        }
        if sheetOpen {
            #expect(sawVisible && sawHidden, "Die Folge muss beide Zustände durchlaufen")
        }
    }

    @Test("Blatt offen: Platzregel an den Schwellen 579 und 580")
    func sheetRuleAtTheThreshold() {
        #expect(!PlayerChromeMetrics(windowWidth: 579).infoBlockFitsBesideSheet)
        #expect(PlayerChromeMetrics(windowWidth: 580).infoBlockFitsBesideSheet)
        #expect(!PlayerChromeMetrics(windowWidth: 402).infoBlockFitsBesideSheet)
    }

}

/// AX5 und Live: dieselbe Bühne (`PhonePlayerChromeMeasureHostedTests`), in einer Erweiterung wegen der Typlänge.
extension PhonePlayerChromeMeasureHostedTests {
    // MARK: - AX5

    private static let ax5 = UIContentSizeCategory.accessibilityExtraExtraExtraLarge

    /// (Größe, kompakte Höhe, erwartete Stufe der Pille „Wiedergabe“ bei AX5 im Film). Die Stufe ist die Wahl von
    /// `ViewThatFits` (B-901): Passt der Titel mit seiner Mindestbreite neben die Textpille, bleibt der Text; sonst Symbol.
    nonisolated static let ax5Cases: [AX5Case] = [
        AX5Case(size: CGSize(width: 375, height: 667), compactHeight: false, variant: "waagerecht-symbol"),
        AX5Case(size: CGSize(width: 393, height: 852), compactHeight: false, variant: "waagerecht-symbol"),
        AX5Case(size: CGSize(width: 852, height: 393), compactHeight: true, variant: "waagerecht-text")
    ]

    struct AX5Case: Sendable {
        let size: CGSize
        let compactHeight: Bool
        let variant: String
    }

    @Test("AX5, Film: Titelspalte hat ihre Mindestbreite, die Pille wählt die erwartete Stufe, Name bleibt", arguments: ax5Cases)
    func accessibilityFiveTitleColumnAndVariant(testCase: AX5Case) async throws {
        let stage = try await makeStage(.film, size: testCase.size, type: .accessibility5, compactHeight: testCase.compactHeight)
        defer { stage.close() }
        let minimum = scaledHeadline(80, Self.ax5)
        let column = try frame(stage, "player.titleColumn")
        #expect(column.width >= minimum - stage.pixel * 2, "Titelspalte \(column.width) < Mindestbreite \(minimum)")
        let chrome = PlayerChromeMetrics(windowWidth: testCase.size.width)
        let pills = try frame(stage, "player.pills")
        let right = testCase.size.width - chrome.margin
        #expect(pills.maxX <= right + stage.pixel * 2, "Pillen \(pills) über den Rand \(right)")
        #expect(column.maxX <= pills.minX + stage.pixel * 2, "Titelspalte \(column) überlappt die Pillen \(pills)")
        #expect(suffix(stage, "player.pillVariant.") == testCase.variant, "Stufe \(suffix(stage, "player.pillVariant.") ?? "–")")
        // Der VoiceOver-Name der Pille bleibt auch im Symbolzustand.
        #expect(suffix(stage, "player.pillName.slider.horizontal.3=") == "Wiedergabe-Einstellungen")
        if testCase.variant.hasSuffix("symbol") {
            // Symbolzustand: nur das Symbol, mindestens 44 × 44, deutlich schmaler als eine Textpille.
            #expect(pills.width >= 44 - stage.pixel && pills.height >= 44 - stage.pixel, "Symbol-Pille \(pills)")
        }
    }

    /// Die gemessene Stufe je Größe und Archivmodus bei AX5 (B-940, Nutzerentscheid 2026-12-05): Stufe
    /// von `ViewThatFits` im unteren Live-Block und Anordnung der Pillenreihe. Hochkant fallen die Pillen auf Symbole zurück,
    /// wenn sie auch untereinander nicht in die Breite passen; quer bleibt alles in einer Zeile (Senderzeile gekürzt).
    nonisolated static let liveStageTable: [String: (stage: String, variant: String)] = [
        "375-offered": ("symboleDarunter", "waagerecht-symbol"), "375-timeShifted": ("symboleDarunter", "waagerecht-symbol"),
        "393-offered": ("pillenSenkrecht", "senkrecht-text"), "393-timeShifted": ("symboleDarunter", "waagerecht-symbol"),
        "852-offered": ("zeileSymboleGekuerzt", "waagerecht-symbol"),
        "852-timeShifted": ("zeileSymboleGekuerzt", "waagerecht-symbol")
    ]

    /// Live bei AX5 mit allen drei Pillen: „Von vorn“ bzw. „Zurück zu Live“, „Sender“, „Wiedergabe“. Die Pillen bleiben
    /// im Rand, tragen ihre Namen, und „Schließen“ bleibt erreichbar: im Fenster, 44 × 44, von keinem anderen Element überdeckt.
    @Test("AX5, Live mit drei Pillen: Rückfall der Pillen, Namen, „Schließen“ erreichbar",
          arguments: ax5Cases, [ArchiveControlsState.Mode.offered, .timeShifted])
    func accessibilityFiveLivePillsAndClose(testCase: AX5Case, mode: ArchiveControlsState.Mode) async throws {
        let stage = try await makeStage(
            .live(mode), size: testCase.size, type: .accessibility5, compactHeight: testCase.compactHeight
        )
        defer { stage.close() }
        let chrome = PlayerChromeMetrics(windowWidth: testCase.size.width)
        let label = "\(testCase.size) \(mode)"
        let variant = try #require(suffix(stage, "player.pillVariant."), "\(label): keine Pillenstufe gemeldet")
        let liveStage = try #require(suffix(stage, "player.liveStage."), "\(label): keine Stufe des Live-Blocks gemeldet")
        // Die Ist-Stufe (Wahl von `ViewThatFits` in `bottomBlockContent`) steht fest und wird **außerhalb** der bekannten
        // Fehler exakt verglichen: Ein Umsortieren, Aussetzen oder Hinzufügen einer Stufe schlägt hier fehl.
        let expected = Self.liveStageTable["\(Int(testCase.size.width))-\(mode)"]
        #expect(expected?.stage == liveStage, "\(label): Live-Stufe \(liveStage), erwartet \(expected?.stage ?? "–")")
        #expect(expected?.variant == variant, "\(label): Pillenstufe \(variant), erwartet \(expected?.variant ?? "–")")
        let pills = try frame(stage, "player.pills")
        let right = testCase.size.width - chrome.margin
        // B-940 (vorher bekannter Fehler): Die Pillenreihe bleibt bei AX5 auf jeder Breite im Rand.
        #expect(pills.minX >= chrome.margin - stage.pixel * 2 && pills.maxX <= right + stage.pixel * 2, "\(label): Pillen \(pills)")
        // Jede Pille ist ein eigenes Ziel von mindestens 44 × 44 pt, auch als Symbol.
        for (key, pill) in stage.frames where key.hasPrefix("player.pillName.") {
            #expect(pill.width >= 44 - stage.pixel && pill.height >= 44 - stage.pixel, "\(label): \(key) \(pill)")
        }
        // Der übergebene VoiceOver-Schlüssel (`accessibilityLabel`) aller drei Pillen, auch wenn nur das Symbol sichtbar
        // ist. Die Großanzeige liest den separat übergebenen `title` und wird hier nicht geprüft; die tatsächliche
        // VoiceOver-Ausgabe bleibt Teil der Geräteabnahme.
        let archiveSymbol = mode == .timeShifted ? "dot.radiowaves.left.and.right" : "backward.end.fill"
        let archiveName = mode == .timeShifted ? "Zurück zu Live" : "Von vorn"
        #expect(suffix(stage, "player.pillName.\(archiveSymbol)=") == archiveName, "\(label): Archiv-Pille \(stage.frames.keys.sorted())")
        #expect(suffix(stage, "player.pillName.list.bullet=") == "Sender", "\(label)")
        #expect(suffix(stage, "player.pillName.slider.horizontal.3=") == "Wiedergabe-Einstellungen", "\(label)")
        // „Schließen“: im Fenster, 44 × 44 und nicht überdeckt.
        let close = try frame(stage, "player.close")
        let window = CGRect(origin: .zero, size: testCase.size)
        #expect(window.contains(close), "\(label): Schließen \(close) außerhalb")
        #expect(near(close.width, 44, stage) && near(close.height, 44, stage), "\(label): Schließen \(close)")
        let bottom = try frame(stage, "player.bottom")
        // B-940 (vorher bekannter Fehler): Auch quer und zeitversetzt reicht der untere Block nicht bis „Schließen“.
        #expect(!close.intersects(bottom), "\(label): Schließen \(close) wird vom unteren Block \(bottom) überdeckt")
        #expect(!close.intersects(pills), "\(label): Schließen \(close) wird von den Pillen \(pills) überdeckt")
        if let badge = stage.frames["player.badge"] {
            #expect(!close.intersects(badge), "\(label): Schließen \(close) wird vom Abzeichen \(badge) überdeckt")
        }
    }

    /// B-940: Bei **Standardschrift** und langer Senderzeile urteilt die Stufenwahl nur über die Pillen. Die
    /// Senderzeile behält sichtbaren Platz, die Pillen bleiben im Rand, quer bleibt „Schließen“ frei.
    struct LongSenderCase: Sendable, CustomTestStringConvertible {
        let size: CGSize
        let mode: ArchiveControlsState.Mode?
        let compactHeight: Bool
        let stage: String
        var testDescription: String { "\(Int(size.width))×\(Int(size.height)) \(mode.map { "\($0)" } ?? "ohne Archiv") → \(stage)" }
    }

    nonisolated static let longSenderCases: [LongSenderCase] = [
        // Hochkant, zwei Pillen: passen nebeneinander unter die Senderzeile.
        LongSenderCase(size: CGSize(width: 393, height: 852), mode: nil, compactHeight: false, stage: "pillenDarunter"),
        // Hochkant, drei Pillen auf dem kleinen iPhone: „Von vorn“ allein darüber (B-891).
        LongSenderCase(size: CGSize(width: 375, height: 667), mode: .offered, compactHeight: false, stage: "archivAllein"),
        // Quer: eine Zeile, Senderzeile gekürzt neben den Symbolen.
        LongSenderCase(size: CGSize(width: 852, height: 393), mode: .offered, compactHeight: true, stage: "zeileSymboleGekuerzt"),
        LongSenderCase(size: CGSize(width: 852, height: 393), mode: .timeShifted, compactHeight: true, stage: "zeileSymboleGekuerzt")
    ]

    nonisolated static let longSenderName =
        "Ein sehr langer Sendername mit Zusatz HD und Regionalfenster Nordrhein-Westfalen und noch mehr Text"

    @Test("Standardschrift, lange Senderzeile: Stufe über die Pillen, Senderzeile sichtbar, Pillen im Rand", arguments: longSenderCases)
    func longSenderNameAtStandardSize(testCase: LongSenderCase) async throws {
        let stage = try await makeStage(
            .live(testCase.mode), size: testCase.size, compactHeight: testCase.compactHeight, title: Self.longSenderName
        )
        defer { stage.close() }
        let label = testCase.testDescription
        let chrome = PlayerChromeMetrics(windowWidth: testCase.size.width)
        let right = testCase.size.width - chrome.margin
        #expect(suffix(stage, "player.liveStage.") == testCase.stage, "\(label): Stufe \(suffix(stage, "player.liveStage.") ?? "–")")
        let pills = try frame(stage, "player.pills")
        #expect(pills.minX >= chrome.margin - stage.pixel * 2 && pills.maxX <= right + stage.pixel * 2, "\(label): Pillen \(pills)")
        // Sichtbarer Platz für die gekürzte Senderzeile: mindestens ein Drittel der Breite zwischen den Rändern.
        let sender = try frame(stage, "player.senderInfo")
        #expect(sender.width >= (right - chrome.margin) / 3, "\(label): Senderzeile nur \(sender.width) pt")
        #expect(sender.minX >= chrome.margin - stage.pixel * 2 && sender.maxX <= right + stage.pixel * 2, "\(label): Senderzeile \(sender)")
        if testCase.compactHeight {
            #expect(!sender.intersects(pills), "\(label): Senderzeile \(sender) überlappt die Pillen \(pills)")
        }
        let close = try frame(stage, "player.close")
        let bottom = try frame(stage, "player.bottom")
        #expect(!close.intersects(bottom), "\(label): Schließen \(close) wird vom unteren Block \(bottom) überdeckt")
    }

    @Test("AX5: kleine Transportzeile sichtbar, Zeiten innerhalb des Rands", arguments: ax5Cases)
    func accessibilityFiveTransportAndTimes(testCase: AX5Case) async throws {
        let stage = try await makeStage(.film, size: testCase.size, type: .accessibility5, compactHeight: testCase.compactHeight)
        defer { stage.close() }
        let position = try frame(stage, "player.time.position")
        let rest = try frame(stage, "player.time.rest")
        #expect(rest.minX > position.maxX, "Zeiten überlappen: \(position) / \(rest)")
        let right = testCase.size.width - PlayerChromeMetrics(windowWidth: testCase.size.width).margin
        #expect(rest.maxX <= right + stage.pixel * 2, "Zeit \(rest.maxX)")
        #expect(stage.frames["player.inline"] != nil, "Transportzeile fehlt")
    }

    @Test("Zeiten „9:59:59“ und „−9:59:59“ passen bei 375 in Tabellenziffern (ersetzt die Festbreiten-Fassung)",
          arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func timesFitAt375(type: DynamicTypeSize) async throws {
        let shot = try await makeStage(.film, size: CGSize(width: 375, height: 667), type: type)
        defer { shot.close() }
        let position = try frame(shot, "player.time.position")
        let rest = try frame(shot, "player.time.rest")
        #expect(rest.minX > position.maxX, "\(type): „9:59:59“ und „−9:59:59“ überlappen: \(position) / \(rest)")
        #expect(rest.maxX <= 375 - 20 + shot.pixel * 2, "\(type): Restzeit über den Rand: \(rest)")
    }

    // MARK: - Live

    @Test("Live: unterer Block auf der Randlinie, Mittelgruppe nur Play", arguments: [
        CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)
    ])
    func liveEdgeLine(size: CGSize) async throws {
        let shot = try await makeStage(.live(nil), size: size, compactHeight: size.height < size.width)
        defer { shot.close() }
        let margin = PlayerChromeMetrics(windowWidth: size.width).margin
        let bottom = try frame(shot, "player.bottom")
        #expect(near(bottom.minX, margin, shot), "Live-Block links \(bottom.minX) ≠ \(margin)")
        let play = try frame(shot, "player.play")
        #expect(near(play.width, 80, shot))
        #expect(shot.frames["player.skipBack"] == nil && shot.frames["player.skipForward"] == nil)
    }
}
#endif
