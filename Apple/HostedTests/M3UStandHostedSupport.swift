import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Welt des Folgenstands der M3U-Seite** (B-908 P5d-3b, Plan §29.29.4): zwei Fassungen („a“ = Einstieg, „b“ =
/// fremd) desselben Titels im Katalog, **gestempelte** Fortschrittszeilen der fremden Fassung und der **echte** Leser. Alle Titel,
/// Kennungen und Gruppen sind erfunden. Als Protokoll gehalten, damit die Xtream-Seite (P5d-4) die Testkörper wiederverwendet.
@MainActor protocol M3UStandWorld: M3UVersionWorld {}

/// Ein gestempelter Fortschritt einer Folge. `updated` ist die Sekunde seit der Basiszeit (größer heißt jünger).
struct StandRow {
    var version = "b"
    var season = 1
    var number: Int
    var position = 600.0
    var duration = 1_800.0
    var finished = false
    var updated: TimeInterval = 100
}

/// Ein Leser, dessen Aufrufe einzeln angehalten und in beliebiger Reihenfolge freigegeben werden (nur Tests).
final class StandReaderLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<Int> = []
    private var calls = 0
    private let readings: [Int: TitleEpisodeStandReading]
    private let fallback: TitleEpisodeStandReading?

    init(readings: [Int: TitleEpisodeStandReading], fallback: TitleEpisodeStandReading? = .own) {
        self.readings = readings
        self.fallback = fallback
    }

    var callCount: Int { lock.withLock { calls } }
    /// Wirft der Leser (nur für Aufrufe ohne Eintrag und ohne Rückfall).
    struct Failure: Error {}

    func release(_ index: Int) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released.insert(index)
            return waiting.removeValue(forKey: index)
        }
        continuation?.resume()
    }

    /// Der Leser: Aufruf `n` wartet auf `release(n)`.
    var read: EpisodeStandReaders.Read {
        { [self] _, _, _, _, _, _ in
            let index = lock.withLock { () -> Int in calls += 1; return calls }
            await withCheckedContinuation { continuation in
                let immediate = lock.withLock { () -> Bool in
                    if released.contains(index) { return true }
                    waiting[index] = continuation
                    return false
                }
                if immediate { continuation.resume() }
            }
            if let reading = readings[index] { return reading }
            if let fallback { return fallback }
            throw Failure()
        }
    }
}

/// Ein Rig: die gehostete Seite samt Nähten.
@MainActor struct StandRig {
    let hosted: M3UHosted
    let reader: DirectoryDeckReader
    let script: M3ULoadScript
    let choices: StartChoiceProbe
    var recorder: EpisodeStandRecorder { hosted.probe.stand }
    var probe: M3UVersionProbe { hosted.probe }
}

@MainActor extension M3UStandWorld {
    static var titleKey: String { "n:serie|2020" }
    var base: Date { Date(timeIntervalSince1970: 2_000_000_000) }

    /// Katalog, Verzeichnis und gestempelter Fortschritt in den Speicher legen (vor dem Aufbau der Seite).
    func seedStand(
        _ container: ModelContainer, versions: [String] = ["a", "b"], seasons: [Int: Int] = [1: 3], rows: [StandRow],
        hidden: [String] = []
    ) throws {
        let source = sourceSnapshot.id
        let generation = UUID()
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        context.insert(meta)
        for (order, key) in versions.enumerated() {
            context.insert(CachedSeries(
                sourceID: source, groupTitle: group(key), seriesKey: key, displayTitle: "Serie \(key)",
                importOrder: order, generation: generation, titleKey: Self.titleKey
            ))
            for season in seasons.keys.sorted() {
                for number in 1...(seasons[season] ?? 1) {
                    context.insert(CachedChannel(
                        streamID: "\(key)-\(season)-\(number)", name: "Folge", groupTitle: group(key), kind: .series,
                        sourceID: source, seriesKey: key, seasonNumber: season, episodeNumber: number,
                        importOrder: order, generation: generation, titleKey: ""
                    ))
                }
            }
        }
        for row in rows { context.insert(stamped(row)) }
        for key in hidden { context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: group(key))) }
        try context.save()
    }

    /// Die gestempelte Fortschrittszeile (Stempel über den Trichter bei geöffnetem Schreib-Gate).
    func stamped(_ row: StandRow) -> WatchProgress {
        let progress = WatchProgress(
            streamID: "\(row.version)-\(row.season)-\(row.number)", sourceID: sourceSnapshot.id, kind: .series,
            positionSeconds: row.position, durationSeconds: row.duration, finished: row.finished
        )
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            _ = SyncedTitleFields.fill(
                progress, titleKey: Self.titleKey, seasonNumber: row.season, episodeNumber: row.number, parentSeriesStreamID: nil
            )
        }
        progress.updatedAt = base.addingTimeInterval(row.updated)
        return progress
    }

    func addRow(_ rig: StandRig, _ row: StandRow) throws {
        rig.hosted.container.mainContext.insert(stamped(row))
        try rig.hosted.container.mainContext.save()
    }

    /// Eine Seite mit dem echten Leser; wartet, bis sie geladen ist und die erste Lesung erledigt ist.
    func standRig(
        rows: [StandRow], versions: [String] = ["a", "b"], hidden: [String] = [], seasons: [Int: Int] = [1: 3],
        preferred: String? = nil, model: ParentalControlModel? = nil,
        waitsForRead: Bool = true, mode: DetailDirectoryVisit? = nil, holds: [EpisodeStandRecorder.Hold] = [],
        reader standReader: EpisodeStandReaders.Read? = nil, frameHeight: CGFloat = 852
    ) async throws -> StandRig {
        let reader = DirectoryDeckReader()
        provideDirectory(reader, keys: versions)
        let script = M3ULoadScript()
        for key in versions { script.set(episodes(key, seasons: seasons), for: dirRef(key)) }
        let choices = StartChoiceProbe()
        let hosted = try hostM3U(
            reader: reader, script: script, model: model, mode: mode, preferred: preferred,
            seed: { try seedStand($0, versions: versions, seasons: seasons, rows: rows, hidden: hidden) }, startChoice: choices, frameHeight: frameHeight
        )
        hosted.probe.recordsOnly = true
        hosted.probe.stand.reader = standReader
        // Gesetzt, bevor die erste Aufgabe der Seite läuft (die Aufgaben beginnen erst nach diesem synchronen Block).
        holds.forEach { hosted.probe.stand.gate($0).holds = true }
        let rig = StandRig(hosted: hosted, reader: reader, script: script, choices: choices)
        // Nur wer die erste Lesung abwarten will, wartet hier: Wo ein Halter den Lauf anhält oder die Seite keine Prüfnaht hat, käme
        // die Bedingung nie — die Tests warten dort auf ihr Ereignis (Halter, Quittung, Zähler), nicht auf eine Frist.
        if waitsForRead { await settleLong { page(hosted)?.phase == .loaded && rig.recorder.finishes >= 1 } }
        return rig
    }

    /// Das gezeigte Bild der Seite (Stände, Ansagen, Knopfziel).
    func shown(_ rig: StandRig) -> EpisodeStandRecorder.Shown? { rig.recorder.images.last }

    func finishedShown(_ rig: StandRig, _ stream: String) -> Bool? { shown(rig)?.snapshots[stream]?.finished }

    func positionShown(_ rig: StandRig, _ stream: String) -> Double? { shown(rig)?.snapshots[stream]?.positionSeconds }

    func button(_ rig: StandRig) -> String? { page(rig.hosted)?.buttonEpisode }

    /// Ein Modell mit PIN und Sperrliste, das **b** sperrt (die Sitzung ist danach gesperrt).
    func lockedModel(group key: String? = nil) async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        _ = await model.setUpPINForVersionTests("1234")
        if let key {
            _ = await model.closeLock(
                group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: group(key)), isRecognized: false
            )
        }
        model.relock()
        return model
    }

    /// Blendet die Gruppe einer Fassung aus einem **zweiten Kontext** aus (oder ein).
    func hideGroup(_ rig: StandRig, _ key: String, hidden: Bool = true) throws {
        let context = ModelContext(rig.hosted.container)
        let title = group(key)
        if hidden {
            context.insert(HiddenGroup(sourceID: sourceSnapshot.id, kind: .series, groupTitle: title))
        } else {
            for row in try context.fetch(FetchDescriptor<HiddenGroup>()) where row.groupTitle == title { context.delete(row) }
        }
        try context.save()
    }

    /// Ein Stempel-Wechsel von außen: der Katalogzähler (wie ein Import) — entwertet die Überlagerung.
    func noteCatalogChanged(_ rig: StandRig) { rig.hosted.model.noteCatalogChanged() }

    // MARK: Gemeinsame Hilfen der Tests (Dialoge, Sperren, „Andere Fassung“)

    func pinModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        _ = await model.setUpPINForVersionTests("1234")
        return model
    }

    /// Sperrt die Gruppe einer Fassung und sperrt die Sitzung: Die Sperrliste greift.
    func lockGroup(_ model: ParentalControlModel, _ key: String) async {
        _ = await model.closeLock(
            group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: group(key)), isRecognized: false
        )
        model.relock()
    }

    func rowDialogFrame(_ rig: StandRig, _ stream: String) -> StartChoiceProbe.Frame? {
        rig.choices.latest.first { key, _ in
            if case .row(let id) = key { return id.hasSuffix("/\(stream)") }
            return false
        }?.value
    }

    /// Tippt eine Zeile und wartet auf die **neue Darstellung** des offenen Dialogs (erst sie trägt die Kennung ihrer Öffnung).
    func openRowDialog(_ rig: StandRig, _ stream: String) async throws -> StartChoiceProbe.Frame {
        // Die Seite kann geladen sein, bevor ihre Zeile gezeichnet ist (unter Last belegt): erst auf die Darstellung warten.
        await settleLong { rowDialogFrame(rig, stream) != nil }
        let frame = try #require(rowDialogFrame(rig, stream), "Zeile \(stream) wurde nie gezeichnet")
        let place = try #require(rig.choices.latest.first { $0.value.announcement == frame.announcement }?.key)
        let seen = rig.choices.observations[place] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[place] ?? 0) > seen && rig.choices.latest[place]?.isOpen() == true }
        return try #require(rig.choices.latest[place])
    }

    func openButtonDialog(_ rig: StandRig) async throws -> StartChoiceProbe.Frame {
        await settleLong { rig.choices.latest[.playButton] != nil }
        let frame = try #require(rig.choices.latest[.playButton])
        let seen = rig.choices.observations[.playButton] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[.playButton] ?? 0) > seen && rig.choices.latest[.playButton]?.isOpen() == true }
        return try #require(rig.choices.latest[.playButton])
    }

    /// Der gescheiterte Start vom Hauptknopf und „Andere Fassung“ → Wahl im Dialog (wie im Bestand `fail`).
    func failAndChoose(
        _ rig: StandRig, failed: EpisodeNumbering?, target: String, waitsLoaded: Bool = true, beforeChoose: () async throws -> Void = {}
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
        dialog.choose(menuID(target))
        await settleLong { shownKey(rig.hosted) == target && (!waitsLoaded || page(rig.hosted)?.phase == .loaded) }
    }

    /// Das Fensterbild als PNG, nur mit gesetztem Verzeichnis in der Umgebung (`ESHS_RESULT_DIR`). Gezeichnet wird die Ebene der
    /// Ansicht des Hosts (`drawHierarchy` liefert für ein Fenster ohne Szene ein leeres Bild).
    func standShot(_ rig: StandRig, name: String) async {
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
