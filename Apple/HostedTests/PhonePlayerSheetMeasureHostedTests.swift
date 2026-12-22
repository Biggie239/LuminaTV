#if DEBUG
import SwiftUI
import UIKit
import IPTVDesignSystem
import IPTVEPG
import IPTVPlayback
import IPTVPlayerSession
import IPTVSync
import SwiftData
import Testing
@testable import IPTVPlayer_iOS

/// B-898 R9-3 (Plan R9 §7.3): Messtest der drei Blätter auf iPhone und iPad. Die **echten** Blätter samt echter Bedienung
/// mit erfundenen Werten, ohne Engine, Sitzung, Netz und Wartezeit; gemessen werden Rahmen nach dem Auslegen. Die Bühne
/// stammt aus `PhonePlayerChromeMeasureHostedTests` (dort geteilt, nicht doppelt gepflegt).
///
/// Das Senderblatt läuft über einen leeren In-Memory-Speicher: Rahmen, Kopf und Schließen-Knopf stehen auch ohne Zeilen.
extension PhonePlayerChromeMeasureHostedTests {
    enum SheetKind: String, CaseIterable, Sendable {
        case spuren, info, sender
    }

    /// Eine Schrift-und-Größen-Kombination für Kopf und Schließen-Knopf.
    struct SheetHeaderCase: Sendable {
        let type: DynamicTypeSize
        let size: CGSize
        var compact: Bool { size.height < size.width }
    }

    nonisolated static let sheetSizes: [CGSize] = [
        CGSize(width: 393, height: 852), CGSize(width: 852, height: 393),
        CGSize(width: 669, height: 475),
        CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820)
    ]

    nonisolated static let sheetHeaderCases: [SheetHeaderCase] = [
        SheetHeaderCase(type: .large, size: CGSize(width: 393, height: 852)),
        SheetHeaderCase(type: .large, size: CGSize(width: 852, height: 393)),
        SheetHeaderCase(type: .accessibility5, size: CGSize(width: 393, height: 852)),
        SheetHeaderCase(type: .accessibility5, size: CGSize(width: 852, height: 393))
    ]

    // MARK: - Aufbau

    @ViewBuilder
    private func sheet(_ kind: SheetKind, container: ModelContainer) -> some View {
        switch kind {
        case .spuren:
            PhonePlayerTrackSheet(
                audioTracks: [MediaTrackChoice(id: "a1", name: "Deutsch"), MediaTrackChoice(id: "a2", name: "Englisch")],
                subtitleTracks: [MediaTrackChoice(id: "s1", name: "Französisch")],
                currentAudioSelection: .track("a1"), currentSubtitleSelection: .off,
                onSelectAudio: { _ in }, onSelectSubtitle: { _ in },
                currentRate: .normal, onSelectRate: { _ in }, onClose: {}
            )
        case .info:
            let now = Date()
            PhoneProgrammeInfoSheet(
                channelName: "Teststation Eins", logoURL: nil, epgIcon: nil,
                programme: ProgrammeInfo(
                    title: "Testsendung", start: now.addingTimeInterval(-600), stop: now.addingTimeInterval(1200),
                    desc: "Erfundene Beschreibung."
                ),
                next: nil, onClose: {}
            )
        case .sender:
            let sourceID = UUID()
            PhoneChannelListSheet(
                sourceID: sourceID, groupTitle: nil,
                zapController: PlayerZapController(
                    context: LiveZapContext(sourceID: sourceID, groupTitle: nil, startIndex: 0, totalCount: 0, order: .playlist),
                    modelContainer: container
                ),
                onSelect: { _ in true }, onClose: {}
            )
            .modelContainer(container)
            .environment(ParentalControlModel(
                store: KeychainParentalControlStore(), authenticator: LocalDeviceOwnerAuthenticator(), isOffered: false
            ))
        }
    }

    func makeSheetStage(
        _ kind: SheetKind, size: CGSize, type: DynamicTypeSize = .large, compactHeight: Bool = false
    ) async throws -> Stage {
        let holder = ScrubHolder()
        let sink = Sink()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let root = ZStack {
            Color.black
            overlay(
                kind == .spuren ? .film : .live(nil), scrub: holder.binding, sheetOpen: kind == .spuren,
                channelListOpen: kind == .sender, infoOpen: kind == .info
            )
            sheet(kind, container: container)
        }
        .environment(\.dynamicTypeSize, type)
        .environment(\.verticalSizeClass, compactHeight ? .compact : .regular)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .onPreferenceChange(DesignTextKey.self) { sink.texts = $0 }
        let stage = try Stage(root: root, sink: sink, size: size)
        await stage.settle(requiring: "player.sheet.close")
        return stage
    }

    // MARK: - Tests

    @Test("Blätter: Breite 340 aus PlayerChromeMetrics, rechts angedockt, volle Höhe; der Info-Block folgt der Platzregel",
          arguments: SheetKind.allCases, sheetSizes)
    func sheetWidthAndDocking(kind: SheetKind, size: CGSize) async throws {
        let stage = try await makeSheetStage(kind, size: size, compactHeight: size.height < size.width && size.width < 900)
        defer { stage.close() }
        #expect(PlayerChromeMetrics.sheetWidth == 340)
        #expect(PhonePlayerTrackSheet.width == PlayerChromeMetrics.sheetWidth)
        #expect(PhoneProgrammeInfoSheet.width == PlayerChromeMetrics.sheetWidth)
        #expect(PhoneChannelListSheet.width == PlayerChromeMetrics.sheetWidth)
        let sheet = try frame(stage, "player.sheet")
        let label = "\(kind) \(size)"
        #expect(near(sheet.width, 340, stage), "\(label): Breite \(sheet.width)")
        #expect(near(sheet.maxX, size.width, stage), "\(label): rechts \(sheet.maxX)")
        #expect(near(sheet.minY, 0, stage) && near(sheet.height, size.height, stage), "\(label): Höhe \(sheet)")
        // Info-Block-Regel: Mit Platz steht er eine Lücke (48) vor dem Blatt, sonst tritt er zurück.
        let bottom = try frame(stage, "player.bottom")
        if PlayerChromeMetrics(windowWidth: size.width).infoBlockFitsBesideSheet {
            #expect(stage.texts["player.infoBlock"] == "sichtbar", "\(label)")
            #expect(near(sheet.minX - bottom.maxX, PlayerChromeMetrics.sheetGap, stage), "\(label): Lücke \(sheet.minX - bottom.maxX)")
        } else {
            #expect(stage.texts["player.infoBlock"] == "verborgen", "\(label)")
        }
        // B-1005: Bei offenem Blatt blenden Kopfzeile und mittige Steuerung aus (kein Überlagern am Pause-Knopf).
        #expect(stage.texts["player.topRow"] == "verborgen", "\(label): Kopfzeile noch sichtbar")
        #expect(stage.texts["player.centerCluster"] == "verborgen", "\(label): Mittelgruppe noch sichtbar")
    }

    @Test("B-1005: Ohne Blatt sind Kopfzeile und Mittelgruppe sichtbar; bei AX5 verschwindet auch die kleine Transportzeile bei offenem Blatt",
          arguments: [DynamicTypeSize.large, .accessibility5])
    func controlsVisibilityWithoutAndWithSheetAtDuoTabletopSize(type: DynamicTypeSize) async throws {
        let tabletopSize = CGSize(width: 669, height: 475)
        let holder = ScrubHolder()
        let sinkClosed = Sink()
        let closedRoot = ZStack {
            Color.black
            overlay(.live(nil), scrub: holder.binding, sheetOpen: false)
        }
        .environment(\.dynamicTypeSize, type)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(DesignMeasureKey.self) { sinkClosed.frames = $0 }
        .onPreferenceChange(DesignTextKey.self) { sinkClosed.texts = $0 }
        let closedStage = try Stage(root: closedRoot, sink: sinkClosed, size: tabletopSize)
        defer { closedStage.close() }
        await closedStage.settle()
        #expect(closedStage.texts["player.topRow"] == "sichtbar", "\(type): Kopfzeile ohne Blatt")
        #expect(
            closedStage.texts["player.centerCluster"] == (type.isAccessibilitySize ? "verborgen" : "sichtbar"),
            "\(type): Mittelgruppe ohne Blatt"
        )
        #expect((closedStage.frames["player.inline"] != nil) == type.isAccessibilitySize, "\(type): Inline-Steuerung ohne Blatt")

        let openStage = try await makeSheetStage(.info, size: tabletopSize, type: type)
        defer { openStage.close() }
        #expect(openStage.texts["player.topRow"] == "verborgen", "\(type): Kopfzeile mit Blatt")
        #expect(openStage.texts["player.centerCluster"] == "verborgen", "\(type): Mittelgruppe mit Blatt")
        #expect(openStage.frames["player.inline"] == nil, "\(type): Inline-Steuerung muss bei offenem Blatt entfallen")
        #expect(openStage.texts["player.infoBlock"] == "sichtbar", "\(type): Info-Block bleibt links neben dem Blatt")
    }

    @Test("Blätter: Schließen sichtbar 32, Trefferfläche 44, im Innenrand und im Fenster; Titel überdeckt es nicht",
          arguments: SheetKind.allCases, sheetHeaderCases)
    func sheetHeaderAndClose(kind: SheetKind, setup: SheetHeaderCase) async throws {
        let stage = try await makeSheetStage(kind, size: setup.size, type: setup.type, compactHeight: setup.compact)
        defer { stage.close() }
        let label = "\(kind) \(setup.type) \(setup.size)"
        let sheet = try frame(stage, "player.sheet")
        let hit = try frame(stage, "player.sheet.close")
        let glyph = try frame(stage, "player.sheet.closeGlyph")
        #expect(near(hit.width, 44, stage) && near(hit.height, 44, stage), "\(label): Treffer \(hit)")
        #expect(near(glyph.width, 32, stage) && near(glyph.height, 32, stage), "\(label): Kreis \(glyph)")
        #expect(near(hit.maxX, sheet.maxX - PlayerChromeMetrics.sheetEdge, stage), "\(label): Innenrand \(hit.maxX)")
        #expect(hit.minY >= PlayerChromeMetrics.sheetTopInset - stage.pixel * 2, "\(label): oben \(hit.minY)")
        #expect(CGRect(origin: .zero, size: setup.size).contains(hit), "\(label): Schließen \(hit) außerhalb")
        if setup.type == .large { #expect(near(hit.minY, PlayerChromeMetrics.sheetTopInset, stage), "\(label): Oberkante \(hit.minY)") }
        if kind == .spuren {
            let title = try frame(stage, "player.sheet.title")
            #expect(near(title.minX, sheet.minX + PlayerChromeMetrics.sheetEdge, stage), "\(label): Titel \(title)")
            #expect(title.maxX <= hit.minX + stage.pixel * 2, "\(label): Titel \(title) überdeckt Schließen \(hit)")
        }
    }

    @Test("Blatt „Wiedergabe“: Zeilen und Tempo-Chips haben mindestens 44 Trefferhöhe und bleiben im Innenrand",
          arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func trackSheetRowsAndChips(type: DynamicTypeSize) async throws {
        let stage = try await makeSheetStage(.spuren, size: CGSize(width: 393, height: 852), type: type)
        defer { stage.close() }
        let sheet = try frame(stage, "player.sheet")
        let rows = stage.frames.filter { $0.key.hasPrefix("player.sheet.row.") || $0.key.hasPrefix("player.sheet.rate.") }
        #expect(rows.count >= 4, "\(type): nur \(rows.keys.sorted())")
        for (key, rect) in rows {
            #expect(rect.height >= 44 - stage.pixel, "\(type): \(key) \(rect.height) hoch")
            #expect(rect.minX >= sheet.minX + PlayerChromeMetrics.sheetEdge - stage.pixel * 2, "\(type): \(key) links \(rect)")
            #expect(rect.maxX <= sheet.maxX - PlayerChromeMetrics.sheetEdge + stage.pixel * 2, "\(type): \(key) rechts \(rect)")
        }
    }

    @Test("Blatt „Wiedergabe“: Häkchen der aktiven Zeile neben dem Namen, bei Bedienungshilfe-Schrift darunter (Name nicht „D…“ gekürzt)",
          arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5], [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)])
    func activeRowCheckmarkPlacement(type: DynamicTypeSize, size: CGSize) async throws {
        let stage = try await makeSheetStage(.spuren, size: size, type: type, compactHeight: size.height < size.width)
        defer { stage.close() }
        let label = "\(type) \(size)"
        let text = try frame(stage, "player.sheet.rowText.Deutsch")
        let check = try frame(stage, "player.sheet.rowCheck.Deutsch")
        let row = try frame(stage, "player.sheet.row.Deutsch")
        let edge = Spacing.s12
        #expect(text.minX >= row.minX + edge - stage.pixel * 2, "\(label): Name \(text) links aus der Zeile \(row)")
        #expect(check.maxX <= row.maxX - edge + stage.pixel * 2, "\(label): Häkchen \(check) rechts aus der Zeile \(row)")
        if type.isAccessibilitySize {
            #expect(check.minY >= text.maxY - stage.pixel * 2, "\(label): Häkchen \(check) nicht unter dem Namen \(text)")
        } else {
            #expect(check.minX >= text.maxX - stage.pixel * 2, "\(label): Häkchen \(check) nicht neben dem Namen \(text)")
        }
    }
}
#endif
