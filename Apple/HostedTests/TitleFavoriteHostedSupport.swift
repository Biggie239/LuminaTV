import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Welt der gehosteten Titel-Stern-Tests (B-908 P5b-2b, Plan §29.21.8): die echte Hülle mit der echten Filmseite,
/// ein erfundener Katalog („Film a“, „Film b“ …) im Speicher, ein Deck mit der **Generation und Kennung dieses
/// Katalogs** (das Repository liest das Deck frisch und vergleicht beides). Alle Titel und Kennungen sind erfunden.
final class TitleFavoriteContainerBox: @unchecked Sendable {
    var container: ModelContainer?
}

enum TitleFavoriteHosted {
    static let generation = UUID()
    static let key = "t:603"
}

/// Hält das Tor der Synced-Nutzerdaten einer Quelle, bis `release()` gerufen wird (ein fremder Halter). So steht ein
/// Tipp vor dem Tor, ohne dass eine Wartezeit im Spiel ist.
final class TitleFavoriteGateHolder: Sendable {
    private let release = SO6Flag()
    private let held = SO6Flag()
    private let task: Task<Void, Never>

    init(source: UUID) {
        let release = release
        let held = held
        task = Task {
            try? await SourceWriteGate.withExclusiveAccess(sourceID: source, on: .syncedUserData) {
                held.set()
                while !release.isSet { try? await Task.sleep(for: .milliseconds(2)) }
            }
        }
    }

    var isHeld: Bool { held.isSet }
    func finish() async {
        release.set()
        await task.value
    }
}

@MainActor extension DetailVersionWorld {
    /// Das Deck mit der Kennung und der Generation des Katalogs von `favSeed`.
    func favDeck(_ ids: [String], entry: String) -> TitleVersionDeckResult {
        .deck(TitleVersionDeck(
            entry: .film(sourceID: sourceSnapshot.id, streamID: entry),
            scope: TitleVersionLookup.Scope(sourceID: sourceSnapshot.id, kind: .vod, titleKey: TitleFavoriteHosted.key),
            generation: TitleFavoriteHosted.generation, versions: ids.map(row)
        ))
    }

    func favProvide(_ reader: DetailVersionDeckReader, ids: [String]) {
        for entry in ids { reader.set(favDeck(ids, entry: entry), for: entry) }
    }

    /// Quelle, Katalog (Fassungen `ids`) und vorhandene Favoritenzeilen (`rows`, ohne Kennung) im Speicher.
    func favSeed(_ box: TitleFavoriteContainerBox, ids: [String], rows: [String]) -> (ModelContainer) throws -> Void {
        let source = sourceSnapshot.id
        return { container in
            box.container = container
            let context = ModelContext(container)
            let row = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
            row.id = source
            context.insert(row)
            let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
            for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(TitleFavoriteHosted.generation, for: kind) }
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
            context.insert(meta)
            for id in ids {
                context.insert(CachedChannel(
                    streamID: id, name: "Film \(id)", groupTitle: "Frei", kind: .vod, sourceID: source,
                    generation: TitleFavoriteHosted.generation, titleKey: TitleFavoriteHosted.key
                ))
            }
            for id in rows { context.insert(FavoriteChannel(channelStreamID: id, sourceID: source, kind: .vod)) }
            try context.save()
        }
    }

    /// Die Seite mit Titel-Stern: das Schreib-Gate **der Auswahl** ist über die Prüfnaht offen.
    func favHost(
        ids: [String], reader: DetailVersionDeckReader, rows: [String] = [], model: ParentalControlModel? = nil,
        typeSize: DynamicTypeSize = .large, attachScene: Bool = false, dark: Bool = false,
        visit: DetailVersionVisit? = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true)
    ) throws -> (hosted: DetailVersionHosted, container: ModelContainer) {
        let box = TitleFavoriteContainerBox()
        let hosted = try host(
            reader: reader, visit: visit, model: model, typeSize: typeSize, attachScene: attachScene,
            seed: favSeed(box, ids: ids, rows: rows)
        )
        hosted.probe.titleStarGate = { TitleGroupingReleaseGate.$testOverride.withValue(true) { TitleGroupingReleaseGate.snapshot.isOpen } }
        if dark { hosted.window.overrideUserInterfaceStyle = .dark }
        return (hosted, box.container!)
    }

    /// Die Stream-Kennungen aller Favoritenzeilen, frisch aus dem Speicher.
    func favRows(_ container: ModelContainer) throws -> [String] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).map(\.channelStreamID).sorted()
    }

    /// Löst den Tipp des jüngsten Sterns aus, **innerhalb** des echten Schreib-Gates (C4): Der Task erbt die Öffnung.
    func favTap(_ hosted: DetailVersionHosted, index: Int? = nil) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let frame = index.map { hosted.probe.favoriteFrames[$0] } ?? hosted.probe.favoriteFrames.last
            frame?.tap()
        }
    }

    /// Wartet, bis der Tipp vor dem Tor der Quelle steht (hinter dem fremden Halter).
    func favWaitQueued(source: UUID) async {
        for _ in 0..<200 {
            if await SourceWriteGate.syncedUserData.state(sourceID: source).waiting > 0 { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func favWaitHolder(_ holder: TitleFavoriteGateHolder) async {
        for _ in 0..<200 where !holder.isHeld { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Das Fensterbild als PNG, nur mit gesetztem Verzeichnis in der Umgebung (`TFHS_RESULT_DIR`). Die Wartezeit für ein
    /// ruhiges Bild (0,8 s) liegt hinter der Prüfung des Verzeichnisses: Ohne Bild — etwa in der CI — wartet der Test nicht.
    func favShot(_ window: UIWindow, name: String) async {
        guard let directory = ProcessInfo.processInfo.environment["TFHS_RESULT_DIR"], !directory.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(800))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
#endif
