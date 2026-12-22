import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Welt des Folgenstands der Xtream-Seite** (B-908 P5d-4, Plan §29.29.4): Fassungen („a“ = Einstieg,
/// „b“/„c“/„d“ = fremd) desselben Titels im Katalog, **gestempelte** Fortschrittszeilen der fremden Fassung und der **echte**
/// Leser. Alle Titel, Kennungen und Gruppen sind erfunden.
@MainActor protocol SeriesStandWorld: SeriesVersionWorld {}

/// Ein gestempelter Xtream-Fortschritt einer Folge. `updated` ist die Sekunde seit der Basiszeit (größer heißt jünger).
struct XtreamStandRow {
    var version = "b"
    var season = 1
    var number: Int
    var position = 600.0
    var duration = 1_800.0
    var finished = false
    var updated: TimeInterval = 100
}

/// Ein Rig: die gehostete Xtream-Seite samt Nähten.
@MainActor struct XtreamStandRig {
    let hosted: SeriesHosted
    let reader: DetailVersionDeckReader
    let script: SeriesLoadScript
    let choices: StartChoiceProbe
    var recorder: EpisodeStandRecorder { hosted.probe.stand }
    var probe: SeriesVersionProbe { hosted.probe }
}

@MainActor extension SeriesStandWorld {
    static var standTitleKey: String { "t:1" }
    var standBaseDate: Date { Date(timeIntervalSince1970: 2_000_000_000) }

    /// Basis-Nummer je Fassung: Folge `(season, number)` hat Kennung `base + season * 10 + number`.
    func episodeBase(for version: String) -> Int {
        switch version {
        case "a", "100": 1_000
        case "b", "200": 2_000
        case "c": 3_000
        case "d": 4_000
        default: 5_000
        }
    }

    func episodeStreamID(_ version: String, _ season: Int, _ number: Int) -> String {
        String(episodeBase(for: version) + season * 10 + number)
    }

    func groupTitle(for version: String) -> String {
        version == "a" ? "DE | Serien" : "EN | Series \(version)"
    }

    /// Katalog und gestempelter Fortschritt in den Speicher legen (vor dem Aufbau der Seite).
    func seedStand(
        _ container: ModelContainer, versions: [String] = ["a", "b"], rows: [XtreamStandRow], hidden: [String] = []
    ) throws {
        let source = sourceSnapshot.id
        let generation = UUID()
        let context = container.mainContext
        let sourceRow = Source(kind: .xtream, displayName: sourceSnapshot.displayName)
        sourceRow.id = source
        context.insert(sourceRow)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        context.insert(meta)
        for (order, id) in versions.enumerated() {
            context.insert(CachedChannel(
                streamID: id, name: "Serie \(id)", groupTitle: groupTitle(for: id), kind: .series,
                sourceID: source, importOrder: order, generation: generation, titleKey: Self.standTitleKey
            ))
        }
        for row in rows { context.insert(stamped(row)) }
        for id in hidden { context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: groupTitle(for: id))) }
        try context.save()
    }

    /// Die gestempelte Fortschrittszeile einer Xtream-Folge (mit `parentSeriesStreamID` und `titleKey`).
    func stamped(_ row: XtreamStandRow) -> WatchProgress {
        let progress = WatchProgress(
            streamID: episodeStreamID(row.version, row.season, row.number), sourceID: sourceSnapshot.id, kind: .series,
            positionSeconds: row.position, durationSeconds: row.duration, finished: row.finished
        )
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            _ = SyncedTitleFields.fill(
                progress, titleKey: Self.standTitleKey, seasonNumber: row.season, episodeNumber: row.number,
                parentSeriesStreamID: row.version
            )
        }
        progress.updatedAt = standBaseDate.addingTimeInterval(row.updated)
        return progress
    }

    func addRow(_ rig: XtreamStandRig, _ row: XtreamStandRow) throws {
        rig.hosted.container.mainContext.insert(stamped(row))
        try rig.hosted.container.mainContext.save()
    }

    /// Eine Xtream-Seite mit dem echten Leser; wartet, bis sie geladen ist und die erste Lesung erledigt ist.
    func standRig(
        entry: String = "a", rows: [XtreamStandRow], versions: [String] = ["a", "b"], hidden: [String] = [],
        seasons: [Int: Int] = [1: 3], preferred: String? = nil, model: ParentalControlModel? = nil,
        waitsForRead: Bool = true, mode: DetailVersionVisit? = nil, holds: [EpisodeStandRecorder.Hold] = [],
        reader standReader: EpisodeStandReaders.Read? = nil, frameHeight: CGFloat = 852,
        existingContainer: ModelContainer? = nil, skipSeed: Bool = false,
        downloads: DownloadUIController? = nil, generation: DetailCatalogGeneration = DetailCatalogGeneration(),
        beforeHost: @escaping (ModelContainer, DetailMetadataStore) throws -> Void = { _, _ in }
    ) async throws -> XtreamStandRig {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: versions)
        let script = SeriesLoadScript()
        for id in versions { script.set(seriesInfo(base: episodeBase(for: id), seasons: seasons), for: id) }
        let choices = StartChoiceProbe()
        let hosted = try hostSeries(
            entry: entry, reader: reader, script: script, model: model, mode: mode, preferred: preferred,
            generation: generation, downloads: downloads, startChoice: choices, frameHeight: frameHeight,
            existingContainer: existingContainer,
            seed: { container, store in
                if !skipSeed { try seedStand(container, versions: versions, rows: rows, hidden: hidden) }
                try beforeHost(container, store)
            }
        )
        hosted.probe.recordsOnly = true
        hosted.probe.stand.reader = standReader
        holds.forEach { hosted.probe.stand.gate($0).holds = true }
        let rig = XtreamStandRig(hosted: hosted, reader: reader, script: script, choices: choices)
        if waitsForRead { await settleLong { page(hosted)?.phase == .loaded && rig.recorder.finishes >= 1 } }
        return rig
    }

    func shown(_ rig: XtreamStandRig) -> EpisodeStandRecorder.Shown? { rig.recorder.images.last }
    func finishedShown(_ rig: XtreamStandRig, _ stream: String) -> Bool? { shown(rig)?.snapshots[stream]?.finished }
    func positionShown(_ rig: XtreamStandRig, _ stream: String) -> Double? { shown(rig)?.snapshots[stream]?.positionSeconds }
    func button(_ rig: XtreamStandRig) -> String? { page(rig.hosted)?.buttonEpisode }

    func pinModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        _ = await model.setUpPINForVersionTests("1234")
        return model
    }

    func lockedModel(group id: String? = nil) async -> ParentalControlModel {
        let model = await pinModel()
        if let id { await lockGroup(model, id) } else { model.relock() }
        return model
    }

    func lockGroup(_ model: ParentalControlModel, _ id: String) async {
        _ = await model.closeLock(
            group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: groupTitle(for: id)),
            isRecognized: false
        )
        model.relock()
    }

    func hideGroup(_ rig: XtreamStandRig, _ id: String, hidden: Bool = true) throws {
        let context = ModelContext(rig.hosted.container)
        let title = groupTitle(for: id)
        if hidden {
            context.insert(HiddenGroup(sourceID: sourceSnapshot.id, kind: .series, groupTitle: title))
        } else {
            for row in try context.fetch(FetchDescriptor<HiddenGroup>()) where row.groupTitle == title { context.delete(row) }
        }
        try context.save()
    }

    func rowDialogFrame(_ rig: XtreamStandRig, _ stream: String) -> StartChoiceProbe.Frame? {
        rig.choices.latest[.row(stream)]
    }

    func openRowDialog(_ rig: XtreamStandRig, _ stream: String) async throws -> StartChoiceProbe.Frame {
        // Die Seite kann geladen sein, bevor ihre Zeile gezeichnet ist (unter Last belegt): erst auf die Darstellung warten.
        await settleLong { rowDialogFrame(rig, stream) != nil }
        let frame = try #require(rowDialogFrame(rig, stream), "Zeile \(stream) wurde nie gezeichnet")
        let place = StartChoicePlace.row(stream)
        let seen = rig.choices.observations[place] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[place] ?? 0) > seen && rig.choices.latest[place]?.isOpen() == true }
        return try #require(rig.choices.latest[place])
    }

    func openButtonDialog(_ rig: XtreamStandRig) async throws -> StartChoiceProbe.Frame {
        await settleLong { rig.choices.latest[.playButton] != nil }
        let frame = try #require(rig.choices.latest[.playButton])
        let seen = rig.choices.observations[.playButton] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[.playButton] ?? 0) > seen && rig.choices.latest[.playButton]?.isOpen() == true }
        return try #require(rig.choices.latest[.playButton])
    }

    func failAndChoose(
        _ rig: XtreamStandRig, failed: EpisodeNumbering?, target: String, waitsLoaded: Bool = true,
        beforeChoose: () async throws -> Void = {}
    ) async throws {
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
        try await beforeChoose()
        dialog.choose(target)
        await settleLong { shownSeries(rig.hosted) == target && (!waitsLoaded || page(rig.hosted)?.phase == .loaded) }
    }

    func standShot(_ rig: XtreamStandRig, name: String) async {
        guard let directory = ProcessInfo.processInfo.environment["ESHS_RESULT_DIR"], !directory.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(800))
        rig.hosted.window.layoutIfNeeded()
        guard let view = rig.hosted.window.rootViewController?.view else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(view.bounds)
            view.layer.render(in: context.cgContext)
        }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
#endif
