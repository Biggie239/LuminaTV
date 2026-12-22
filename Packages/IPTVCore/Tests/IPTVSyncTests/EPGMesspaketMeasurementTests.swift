import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// **Messpaket B-905 PR 5** (Plan §4.6 Nr. 5, §10, §21.11, §23.8, §23.11): Import, Platz und Spitze, Füllzeit der
/// Senderliste und der Offline-Vergleich eines gesicherten Anbieter-Feeds — jeweils Schalter zu gegen offen,
/// abwechselnd im selben Prozess über die Test-Nähte (`setSourcesGateForTesting`, `setReadScopeGateForTesting`).
///
/// Läuft nur mit Umgebungsschalter, sonst übersprungen — kein Dauerwerkzeug, nie in der CI:
/// `TEST_RUNNER_B905_MESS=import,space,fill,feed TEST_RUNNER_B905_MESS_OUTPUT=<Ordner>`
/// `TEST_ONLY="IPTVSyncTests/EPGMesspaketMeasurementTests"`
/// - `B905_MESS_ROUNDS` (Standard 3): Runden je Form im Import.
/// - `B905_MESS_FEED` (nur `feed`): Pfad eines gesicherten XMLTV-Körpers. Er wird nur gelesen, nie verändert; der
///   Bericht enthält nur Zählwerte.
///
/// Arme: **zu** = stille Erneuerung einer M3U-Playlist mit abgeleiteter Adresse auf dem Weg von `release/2.0`;
/// **offen/Anbieter** = dieselbe Erneuerung bei offenem Schalter (der Weg, den der Koordinator für den Anbieter-Feed
/// nimmt); **offen/extern** = Abruf einer externen Quelle (`EPGSourceRefresher`, echte Auftragsprüfung, Deckel,
/// Aufbewahrung). Alle schreiben die Kennungsliste. Der „Download" ist eine Kopie der Datei (APFS-Klon), kein Netz.
@Suite(.serialized) struct EPGMesspaketMeasurementTests {
    // MARK: Teil 2 — Import 300.000 Sendungen

    @Test(.enabled(if: Messpaket.wants("import")))
    func importThreeHundredThousandProgrammes() async throws {
        var lines = ["B-905 Messpaket — Import \(ImportCostFixture.total) Sendungen, \(Messpaket.rounds) Runden je Form, "
            + "Arme abwechselnd (Reihenfolge je Runde rotiert)"]
        var samples: [String: [Double]] = [:]
        for shape in MessShape.allCases {
            let feed = try MessFeed.write(shape)
            lines.append("Feed \(shape.rawValue): \(Messpaket.bytes(of: feed)) Byte")
            for round in 0..<Messpaket.rounds {
                let arms = MessArm.allCases.rotated(by: round)
                for arm in arms {
                    let world = try await MessWorld(arm: arm, now: ImportCostFixture.base)
                    let start = ContinuousClock.now
                    let count = try await world.importFeed(feed, now: ImportCostFixture.base)
                    let ms = Messpaket.milliseconds(since: start)
                    let rows = try world.activeRowCount()
                    let size = StoreSize.of(world.files.directory)
                    samples["\(shape.rawValue)|\(arm.rawValue)", default: []].append(ms)
                    lines.append(String(
                        format: "LAUF %@ | %@ | Runde %d | %.0f ms | %d geschrieben | %d sichtbar | %.4f ms je Sendung | Store %d Byte",
                        shape.rawValue, arm.rawValue, round + 1, ms, count, rows, ms / Double(max(count, 1)), size.total
                    ))
                }
            }
        }
        lines.append("Zusammenfassung (ms je Sendung):")
        for shape in MessShape.allCases {
            for arm in MessArm.allCases {
                let values = (samples["\(shape.rawValue)|\(arm.rawValue)"] ?? []).map { $0 / Double(ImportCostFixture.total) }
                lines.append("SUMME \(shape.rawValue) | \(arm.rawValue) | \(Messpaket.stats(values, digits: 4))")
            }
        }
        try Messpaket.write(lines, "import.txt")
    }

    // MARK: Teil 3 — Platz und Spitze

    @Test(.enabled(if: Messpaket.wants("space")))
    func spaceAndPeakOverTwoGenerations() async throws {
        let feed = try MessFeed.write(.grouped)
        let feedBytes = Messpaket.bytes(of: feed)
        var lines = ["B-905 Messpaket — Platz und Spitze, zwei Generationen, Feed gruppiert \(feedBytes) Byte "
            + "(entpackte Datei; Download-Größe gzip bestimmt der Aufrufer am selben Feed)"]
        for arm in MessArm.allCases {
            let world = try await MessWorld(arm: arm, now: ImportCostFixture.base)
            let empty = StoreSize.of(world.files.directory)
            var row = ["PLATZ \(arm.rawValue) | leer \(empty.line)"]
            var count = 0
            for generation in 1...2 {
                let sampler = SizeSampler(directory: world.files.directory)
                count = try await sampler.measure { try await world.importFeed(feed, now: ImportCostFixture.base) }
                let after = StoreSize.of(world.files.directory)
                let peak = sampler.peak
                row.append("G\(generation): Spitze während \(peak.line), danach \(after.line), "
                    + String(format: "%.1f Byte je Sendung über leer", Double(after.total - empty.total) / Double(max(count, 1))))
            }
            lines.append(row.joined(separator: " | "))
            lines.append("  Sendungen je Generation: \(count); sichtbar: \(try world.activeRowCount()); "
                + "Spitze inkl. Download und entpackter Datei: Spitze G2 + \(feedBytes) Byte (+ gzip-Download)")
        }
        try Messpaket.write(lines, "space-\(Messpaket.platform).txt")
    }

    // MARK: Teil 1 (Paket) — Füllzeit der Senderliste mit sechs Beständen

    /// Füllzeit vom Erscheinen der Zeilen (alle sichtbaren Zeilen fragen gleichzeitig) bis zur letzten Antwort —
    /// offen über den echten Seitensammler (`NowNextPageReader`, 40 ms Sammelfenster, je Lesung höchstens 64), zu wie
    /// in der App über Einzellesungen je Zeile. Frisch = neuer Leser und Lesekontext, warm = derselbe noch einmal.
    @Test(.enabled(if: Messpaket.wants("fill"))) @MainActor
    func fillTimeOfTheChannelListWithSixStores() async throws {
        let reps = 5
        let data = try await ReadCostDataset.build(channels: 500, stores: 6, withHidden: true)
        var lines = ["B-905 Messpaket — Füllzeit Liste (Paket), D6 mit Kennungslisten, \(data.rows) Zeilen, Median aus \(reps), ms"]
        for lage in [ReadCostDataset.Lage.a, .c] {
            let all = try data.lookups(lage)
            for size in [12, 64] {
                let lookups = Array(all.prefix(size))
                for gateOpen in [false, true, false, true] {
                    var fresh: [Double] = []
                    var warm: [Double] = []
                    var filled = 0
                    for _ in 0..<reps {
                        let store = await data.fx.store(gateOpen: gateOpen)
                        let reader = Self.reader(store, playlist: data.fx.playlist)
                        let first = try await Self.fill(lookups, gateOpen: gateOpen, store: store, reader: reader, playlist: data.fx.playlist)
                        let second = try await Self.fill(lookups, gateOpen: gateOpen, store: store, reader: reader, playlist: data.fx.playlist)
                        fresh.append(first.ms)
                        warm.append(second.ms)
                        filled = first.filled
                    }
                    lines.append(String(
                        format: "FUELL Lage %@ | %d Zeilen | Schalter %@ | frisch %@ | warm %@ | gefüllt %d/%d",
                        lage.rawValue, size, gateOpen ? "offen" : "zu", Messpaket.stats(fresh, digits: 1),
                        Messpaket.stats(warm, digits: 1), filled, size
                    ))
                }
            }
        }
        try Messpaket.write(lines, "fill-package.txt")
    }

    @MainActor private static func reader(_ store: ProgrammeStore, playlist: UUID) -> NowNextPageReader {
        NowNextPageReader(window: .milliseconds(40)) { lookups, at in
            try await store.nowNextBatch(lookups: lookups, sourceID: playlist, at: at)
        }
    }

    @MainActor private static func fill(
        _ lookups: [LiveProgrammeLayout.ChannelLookup], gateOpen: Bool, store: ProgrammeStore,
        reader: NowNextPageReader, playlist: UUID
    ) async throws -> (ms: Double, filled: Int) {
        let at = EPGReadOrderFixture.t0
        let start = ContinuousClock.now
        let filled: Int
        if gateOpen {
            // Alle Zeilen fragen gleichzeitig (wie beim Erscheinen der Seite); der Sammler bündelt sie.
            let rows = lookups.map { lookup in
                Task { @MainActor in await reader.answer(for: lookup, at: at) }
            }
            var count = 0
            for row in rows {
                let answer = await row.value
                if case .value(let value) = answer.outcome, value.now != nil { count += 1 }
            }
            filled = count
        } else {
            filled = await withTaskGroup(of: Bool.self) { group in
                for lookup in lookups {
                    group.addTask {
                        let value = try? await store.nowNext(lookup: lookup, sourceID: playlist, at: at)
                        return value?.now != nil
                    }
                }
                var count = 0
                for await hit in group where hit { count += 1 }
                return count
            }
        }
        return (Messpaket.milliseconds(since: start), filled)
    }

    // MARK: Zusatz — gesicherter Anbieter-Feed offline

    /// Derselbe Körper bei derselben festen Lesezeit durch alle drei Arme; Zählwerte, Stichprobe aus 200 Sendern
    /// (Jetzt/Gleich und Raster über drei Stunden), Importzeit und Platz. Nur Zählwerte im Bericht.
    @Test(.enabled(if: Messpaket.wants("feed") && Messpaket.value("B905_MESS_FEED") != nil))
    func offlineProviderFeedThroughBothPaths() async throws {
        let feed = URL(fileURLWithPath: try #require(Messpaket.value("B905_MESS_FEED")))
        let now = Date()
        let at = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 1_800).rounded(.down) * 1_800)
        var lines = ["B-905 Messpaket — Offline-Vergleich Anbieter-Feed, \(Messpaket.bytes(of: feed)) Byte, "
            + "Lesezeit fest (halbe Stunde vor dem Lauf), Raster \(at.formatted(.iso8601)) + 3 h"]
        var reads: [MessArm: MessReads] = [:]
        var sample: [String] = []
        for arm in [MessArm.zu, .offenAnbieter, .offenExtern] {
            let world = try await MessWorld(arm: arm, now: now)
            let start = ContinuousClock.now
            let count = try await world.importFeed(feed, now: now)
            let ms = Messpaket.milliseconds(since: start)
            let size = StoreSize.of(world.files.directory)
            let channels = try world.activeChannelIDs()
            if sample.isEmpty { sample = Self.sample(channels.sorted(), size: 200) }
            let read = try await world.read(sample, at: at)
            reads[arm] = read
            lines.append(String(
                format: "WEG %@ | %.0f ms | %d geschrieben | %d sichtbar | %d Sender | Store %d Byte | %.1f Byte je Sendung | "
                    + "Stichprobe: %d mit Jetzt, %d Rasterspuren, %d Rastersendungen",
                arm.rawValue, ms, count, try world.activeRowCount(), channels.count, size.total,
                Double(size.total) / Double(max(count, 1)), read.nowCount, read.laneCount, read.gridCount
            ))
        }
        let base = try #require(reads[.zu])
        for arm in [MessArm.offenAnbieter, .offenExtern] {
            let other = try #require(reads[arm])
            let diff = base.differences(to: other)
            lines.append("VERGLEICH zu ↔ \(arm.rawValue): Jetzt/Gleich gleich \(diff.nowNext == 0 ? "ja" : "nein") "
                + "(\(diff.nowNext) Abweichungen), Raster gleich \(diff.grid == 0 ? "ja" : "nein") (\(diff.grid) Abweichungen; "
                + "davon \(diff.gridMissing) Spur fehlt einseitig, \(diff.gridCount) andere Anzahl, \(diff.gridContent) anderer Inhalt)")
        }
        try Messpaket.write(lines, "feed.txt")
    }

    private static func sample(_ ids: [String], size: Int) -> [String] {
        guard ids.count > size else { return ids }
        let step = Double(ids.count) / Double(size)
        return (0..<size).map { ids[Int(Double($0) * step)] }
    }
}

/// Das Messgerüst selbst (keine Messung, läuft immer): Die Abtastung endet auf jedem Ausgang des Abschnitts.
@Suite struct SizeSamplerTests {
    @Test func aFailedSectionEndsTheSamplingAndPassesTheErrorOn() async throws {
        let sampler = SizeSampler(directory: URL.temporaryDirectory.appending(path: "b905-sampler-\(UUID().uuidString)"))
        await #expect(throws: MessError.self) {
            _ = try await sampler.measure { () async throws -> Int in
                try await Task.sleep(for: .milliseconds(60))
                throw MessError.outcome("Import gescheitert")
            }
        }
        #expect(!sampler.isRunning)
    }

    @Test func aSuccessfulSectionEndsTheSamplingToo() async throws {
        let sampler = SizeSampler(directory: URL.temporaryDirectory.appending(path: "b905-sampler-\(UUID().uuidString)"))
        let value = try await sampler.measure { 7 }
        #expect(value == 7)
        #expect(!sampler.isRunning)
    }
}

// MARK: - Gerüst

enum Messpaket {
    static let environment = ProcessInfo.processInfo.environment

    static func value(_ key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }

    static func wants(_ part: String) -> Bool {
        (value("B905_MESS") ?? "").split(separator: ",").contains { $0 == part }
    }

    static var rounds: Int { max(1, Int(value("B905_MESS_ROUNDS") ?? "") ?? 3) }

    static var output: URL {
        URL(fileURLWithPath: value("B905_MESS_OUTPUT") ?? URL.temporaryDirectory.path, isDirectory: true)
    }

    static var platform: String {
        #if os(tvOS)
        "tvos"
        #else
        "ios"
        #endif
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let span = start.duration(to: .now)
        return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }

    static func bytes(of url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0
    }

    /// „Median [min–max], σ s (n Werte: …)".
    static func stats(_ values: [Double], digits: Int) -> String {
        guard !values.isEmpty else { return "keine Werte" }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
        let format = "%.\(digits)f"
        let single = values.map { String(format: format, $0) }.joined(separator: ", ")
        return "Median \(String(format: format, median)) [\(String(format: format, sorted.first!))–"
            + "\(String(format: format, sorted.last!))], σ \(String(format: format, deviation)) (\(single))"
    }

    static func write(_ lines: [String], _ name: String) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appending(path: name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        print("B905-MESS \(url.path)\n" + lines.joined(separator: "\n"))
    }
}

enum MessShape: String, CaseIterable {
    case grouped = "gruppiert"
    case shuffled = "durchmischt"
}

enum MessArm: String, CaseIterable {
    case zu = "zu/Altweg"
    case offenAnbieter = "offen/Anbieter"
    case offenExtern = "offen/extern"
}

extension Array {
    func rotated(by amount: Int) -> [Element] {
        guard !isEmpty else { return self }
        let shift = amount % count
        return Array(self[shift...] + self[..<shift])
    }
}

/// Der XMLTV-Feed der Importmessung aus `ImportCostFixture` (dieselben Sendungen wie PR 3b).
enum MessFeed {
    static func write(_ shape: MessShape) throws -> URL {
        let url = Messpaket.output.appending(path: "b905-mess-feed-\(shape.rawValue).xml")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: Messpaket.output, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss ZZZ"
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tv>\n"
        text.reserveCapacity(ImportCostFixture.total * 260)
        for channel in 0..<ImportCostFixture.channels {
            text += "<channel id=\"\(ImportCostFixture.identifier(channel))\"><display-name>Sender \(channel)</display-name></channel>\n"
        }
        for dto in ImportCostFixture.programmes(shuffled: shape == .shuffled) {
            text += "<programme channel=\"\(dto.channelTvgID)\" start=\"\(formatter.string(from: dto.start))\" "
                + "stop=\"\(formatter.string(from: dto.stop))\"><title>\(dto.title)</title><desc>\(dto.desc ?? "")</desc></programme>\n"
        }
        text += "</tv>\n"
        try Data(text.utf8).write(to: url)
        return url
    }
}

struct StoreSize {
    var store = 0
    var wal = 0
    var shm = 0
    var total: Int { store + wal + shm }
    var line: String { "\(total) (Store \(store), WAL \(wal), SHM \(shm))" }

    static func of(_ directory: URL) -> StoreSize {
        let base = directory.appending(path: "local.store")
        return StoreSize(
            store: Messpaket.bytes(of: base),
            wal: Messpaket.bytes(of: URL(fileURLWithPath: base.path + "-wal")),
            shm: Messpaket.bytes(of: URL(fileURLWithPath: base.path + "-shm"))
        )
    }
}

/// Tastet die Dateigrößen alle 25 ms ab und merkt die größte Summe — nur während **eines** Abschnitts
/// (`measure`): Start, Abbruch und Abschluss liegen zusammen, jeder Ausgang des Abschnitts (Erfolg, Fehler,
/// Abbruch) beendet die Abtastung und wartet sie ab, bevor der Lauf den Store freigibt.
final class SizeSampler: @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()
    private var maximum = StoreSize()
    private var running = false

    init(directory: URL) { self.directory = directory }

    var peak: StoreSize { lock.withLock { maximum } }
    /// Läuft die Abtastung noch? Nach `measure` immer `false`.
    var isRunning: Bool { lock.withLock { running } }

    func sample() {
        let now = StoreSize.of(directory)
        lock.withLock { if now.total > maximum.total { maximum = now } }
    }

    /// Führt `body` aus und tastet währenddessen ab.
    func measure<Value>(_ body: () async throws -> Value) async throws -> Value {
        lock.withLock { running = true }
        let task = Task.detached { [self] in
            while !Task.isCancelled {
                sample()
                try? await Task.sleep(for: .milliseconds(25))
            }
            sample()
            lock.withLock { running = false }
        }
        do {
            let value = try await body()
            task.cancel()
            await task.value
            return value
        } catch {
            task.cancel()
            await task.value
            throw error
        }
    }
}

/// Ein Messlauf: eigener dateigestützter Store, ein Arm, ein Bestand.
final class MessWorld {
    static let playlistAddress = "https://provider.example/get.php?username=u&password=p&type=m3u"
    static let externalAddress = "https://epg.example.test/guide.xml"

    let files: FileBackedStore
    let device: EPGDevice
    let cache: ChannelCacheRepository
    let arm: MessArm
    let credentials = InMemoryCredentialStore()
    /// Die Playlist, über die gelesen wird (bei „extern" ohne eigene Sendungen: Treffer im externen Bestand).
    let playlist: SourceSnapshot
    /// Der Bestand, in den der Arm schreibt.
    let storeID: UUID

    init(arm: MessArm, now: Date) async throws {
        self.arm = arm
        files = try FileBackedStore()
        device = try EPGDevice(container: files.container, clock: EPGTestClock(now))
        cache = ChannelCacheRepository.make(modelContainer: files.container)
        cache.setSourcesGateForTesting(arm != .zu)
        cache.setEPGAddressStoreForTesting(device.store)
        let reference = UUID()
        playlist = SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "Messung", credentialRef: reference, createdAt: Date())
        try seedSource(playlist, in: files.container)
        try credentials.save(credentialRef: reference, secret: Data(Self.playlistAddress.utf8))
        if arm == .offenExtern {
            storeID = try await device.repository.create(name: "Extern", address: Self.externalAddress)
        } else {
            storeID = playlist.id
        }
    }

    /// Ein Import des Feeds; zurück kommt die Zahl der geschriebenen Sendungen.
    func importFeed(_ feed: URL, now: Date) async throws -> Int {
        let copy: @Sendable () throws -> URL = {
            let url = URL.temporaryDirectory.appending(path: "b905-mess-\(UUID().uuidString).xml")
            try FileManager.default.copyItem(at: feed, to: url)
            return url
        }
        switch arm {
        case .zu, .offenAnbieter:
            let transport = HTTPTransport(
                data: { _ in throw URLError(.notConnectedToInternet) }, downloadFile: { _ in try copy() }
            )
            let outcome = try await SourceImporter(transport: transport, store: credentials, cache: cache)
                .refreshProgrammes(playlist)
            guard case .refreshed(let count) = outcome else { throw MessError.outcome("\(outcome)") }
            return count
        case .offenExtern:
            var refresher = EPGSourceRefresher.make(
                cache: cache, loadAddress: { _ in Self.externalAddress }, download: { _, _ in try copy() }
            )
            refresher.clock = { now }
            let outcome = try await refresher.refreshEPGSource(entryID: storeID)
            guard case .updated(let count, _) = outcome else { throw MessError.outcome("\(outcome)") }
            return count
        }
    }

    private func activeDescriptor() throws -> FetchDescriptor<CachedProgramme> {
        let id: UUID? = storeID
        let generation = try ProgrammeFetch.activeGeneration(sourceID: storeID, in: ModelContext(files.container))
        return FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == id && $0.generation == generation })
    }

    func activeRowCount() throws -> Int {
        try ModelContext(files.container).fetchCount(try activeDescriptor())
    }

    func activeChannelIDs() throws -> Set<String> {
        var descriptor = try activeDescriptor()
        descriptor.propertiesToFetch = [\.channelTvgID]
        return Set(try ModelContext(files.container).fetch(descriptor).map(\.channelTvgID))
    }

    /// Jetzt/Gleich und Raster (3 h) der Stichprobe, gelesen über die Playlist wie in der App.
    func read(_ ids: [String], at: Date) async throws -> MessReads {
        let store = ProgrammeStore.make(modelContainer: files.container)
        await store.setReadScopeGateForTesting(arm != .zu)
        let lookups = ids.compactMap { LiveProgrammeLayout.channelLookup(tvgID: $0, name: $0, shiftSeconds: 0) }
        var reads = MessReads()
        for chunk in lookups.chunked(64) {
            let batch = try await store.nowNextBatch(lookups: chunk, sourceID: playlist.id, at: at)
            for lookup in chunk { reads.nowNext[lookup.tvgKey] = batch.results[lookup] }
        }
        for chunk in lookups.chunked(32) {
            let window = try await store.programmes(lookups: chunk, sourceID: playlist.id, window: at..<at.addingTimeInterval(3 * 3600), resolvingAt: at)
            for lookup in chunk { reads.grid[lookup.tvgKey] = window.lanes[lookup] }
        }
        return reads
    }
}

enum MessError: Error { case outcome(String) }

struct MessReads {
    var nowNext: [String: NowNext] = [:]
    var grid: [String: [GridProgramme]] = [:]

    var nowCount: Int { nowNext.values.filter { $0.now != nil }.count }
    var laneCount: Int { grid.values.filter { !$0.isEmpty }.count }
    var gridCount: Int { grid.values.reduce(0) { $0 + $1.count } }

    struct Differences {
        var nowNext = 0
        var grid = 0
        var gridMissing = 0
        var gridCount = 0
        var gridContent = 0
    }

    func differences(to other: MessReads) -> Differences {
        var diff = Differences()
        for key in Set(nowNext.keys).union(other.nowNext.keys) where nowNext[key] != other.nowNext[key] {
            diff.nowNext += 1
        }
        for key in Set(grid.keys).union(other.grid.keys) {
            let mine = grid[key] ?? []
            let theirs = other.grid[key] ?? []
            guard mine != theirs else { continue }
            diff.grid += 1
            if mine.isEmpty != theirs.isEmpty {
                diff.gridMissing += 1
            } else if mine.count != theirs.count {
                diff.gridCount += 1
            } else {
                diff.gridContent += 1
            }
        }
        return diff
    }
}

extension LiveProgrammeLayout.ChannelLookup {
    /// Schlüssel der Stichprobe: die Beschreibung des Lookups (enthält die Kennung).
    var tvgKey: String { String(describing: self) }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
