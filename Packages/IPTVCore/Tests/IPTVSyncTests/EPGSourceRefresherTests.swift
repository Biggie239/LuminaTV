import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2: `refreshEPGSource` — der Abrufweg für eine externe Quelle, mit den Deckeln aus
/// Plan §4.6 (Grenzen 6 bis 9 aus §8) und den drei Ansatzpunkten der Auftragsprüfung.
@Suite struct EPGSourceRefresherTests {
    private let xml = EPGExternalFixtures.self
    private let secretURL = "https://nutzer:geheimes-passwort@epg.example.test/pfad/xmltv.xml?token=GEHEIM123#frag"

    // MARK: - Erfolg und Fehler

    @Test func aSuccessfulRefreshSwapsInANewGenerationAndClearsTheFailureWord() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.cache.recordProgrammeFailure(sourceID: fx.entryID, word: .download, admit: { true })
        let refresher = fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 3)) }

        let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 3, truncated: false))
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Sendung 0", "Sendung 1", "Sendung 2"])
        let status = try await fx.status(sourceID: fx.entryID)
        #expect(status.failureWord == nil)
        #expect(status.attemptID != nil)
        #expect(status.refreshedAt != nil)
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != nil)
    }

    @Test func aRefreshOnlyWritesProgrammeTables() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 2)) }
            .refreshEPGSource(entryID: fx.entryID)
        let context = ModelContext(fx.container)
        let id = fx.entryID
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == id })) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == id })) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.sourceID == id })) == 0)
    }

    @Test func aMissingAddressWritesTheWordAndNeverDownloads() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 2)) }
            .refreshEPGSource(entryID: fx.entryID)
        let counter = EPGCallCounter()
        let refresher = EPGSourceRefresher(
            cache: fx.cache, loadAddress: { _ in nil },
            download: { _, _ in counter.bump(); return try xml.downloaded("<tv/>") },
            orderGuard: EPGOrderGuardAlwaysValid()
        )

        let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .failed(.addressMissing))
        #expect(counter.value == 0)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .addressMissing)
        #expect(try await fx.titles(sourceID: fx.entryID).count == 2, "Vorhandenes bleibt lesbar")
    }

    @Test func anInvalidStoredAddressCountsAsMissing() async throws {
        let fx = try await ExternalEPGFixture()
        let refresher = fx.refresher(address: "ftp://nein.example/x.xml") { _, _ in try xml.downloaded("<tv/>") }
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .failed(.addressMissing))
    }

    @Test func aFailedDownloadKeepsTheOldStateAndWritesTheWord() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 2, titlePrefix: "Alt")) }
            .refreshEPGSource(entryID: fx.entryID)
        let failing = fx.refresher { _, _ in throw EPGExternalDownloadError.transport(-1009) }

        #expect(try await failing.refreshEPGSource(entryID: fx.entryID) == .failed(.download))

        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .download)
    }

    @Test func downloadFailuresMapToTheirWords() async throws {
        let cases: [(Error, EPGProgrammeFailureWord)] = [
            (EPGExternalDownloadError.http(403), .blocked),
            (EPGExternalDownloadError.http(429), .blocked),
            (EPGExternalDownloadError.http(500), .download),
            (EPGExternalDownloadError.tooLarge, .tooLarge),
            (EPGExternalDownloadError.insecureRedirect, .insecureRedirect),
            (EPGExternalDownloadError.tooManyRedirects, .insecureRedirect),
            (URLError(.notConnectedToInternet), .download),
            (TransportFailure(), .download)
        ]
        for (error, word) in cases {
            let fx = try await ExternalEPGFixture()
            let refresher = fx.refresher { _, _ in throw error }
            #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .failed(word), "\(error)")
            #expect(try await fx.status(sourceID: fx.entryID).failureWord == word)
        }
    }

    @Test func aTooLargeDownloadReceivesTheConfiguredByteLimit() async throws {
        let fx = try await ExternalEPGFixture()
        let seen = EPGLimitBox()
        var limits = EPGExternalLimits.standard
        limits.downloadBytes = 1234
        let refresher = fx.refresher(limits: limits) { _, limit in
            seen.set(limit)
            return try xml.downloaded(xml.xmltv(count: 1))
        }
        _ = try await refresher.refreshEPGSource(entryID: fx.entryID)
        #expect(seen.value == 1234)
        // E4 gesenkt nach dem Messpaket B-905 PR 5 (Nutzerentscheid 2026-12-06); der Sendungsdeckel bleibt.
        #expect(EPGExternalLimits.standard.downloadBytes == 128 * 1024 * 1024)
        #expect(EPGExternalLimits.standard.unpackedBytes == 384 * 1024 * 1024)
        #expect(EPGExternalLimits.standard.programmeCount == 300_000)
    }

    @Test func aFeedInAnUnsupportedArchiveFormatIsNotXMLTV() async throws {
        let fx = try await ExternalEPGFixture()
        // ZIP-Signatur: bekannte Fremdform, `mayContainXMLTV` lehnt sie ab.
        let refresher = fx.refresher { _, _ in
            try xml.downloaded(data: Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x00, 0x00]))
        }
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .failed(.notXMLTV))
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .notXMLTV)
    }

    @Test func aBrokenGzipIsAnUnpackFailure() async throws {
        let fx = try await ExternalEPGFixture()
        let refresher = fx.refresher { _, _ in
            try xml.downloaded(data: Data([0x1F, 0x8B, 0x08, 0x00, 0x01, 0x02, 0x03]))
        }
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .failed(.unpack))
    }

    @Test func anUnpackBombOverTheLimitIsTooLarge() async throws {
        let fx = try await ExternalEPGFixture()
        let big = xml.xmltv(count: 400)
        let packed = try epgGzip(Data(big.utf8))
        var limits = EPGExternalLimits.standard
        limits.unpackedBytes = 2_000
        let refresher = fx.refresher(limits: limits) { _, _ in try xml.downloaded(data: packed) }

        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .failed(.tooLarge))
        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
    }

    /// Der Entpack-Deckel ist eine Obergrenze **einschließlich**: genau so viele Bytes entpackt importiert,
    /// ein Byte zu viel ist `tooLarge` — ohne Zeile im Bestand.
    @Test func anUnpackedFeedExactlyAtTheLimitImportsAndOneByteOverIsTooLarge() async throws {
        let payload = Data(xml.xmltv(count: 4).utf8)
        let packed = try epgGzip(payload)

        let atLimit = try await ExternalEPGFixture()
        var exact = EPGExternalLimits.standard
        exact.unpackedBytes = payload.count
        let accepted = atLimit.refresher(limits: exact) { _, _ in try xml.downloaded(data: packed) }
        #expect(try await accepted.refreshEPGSource(entryID: atLimit.entryID) == .updated(count: 4, truncated: false))

        let overLimit = try await ExternalEPGFixture()
        var tight = EPGExternalLimits.standard
        tight.unpackedBytes = payload.count - 1
        let rejected = overLimit.refresher(limits: tight) { _, _ in try xml.downloaded(data: packed) }
        #expect(try await rejected.refreshEPGSource(entryID: overLimit.entryID) == .failed(.tooLarge))
        #expect(try overLimit.rowCount(sourceID: overLimit.entryID) == 0)
    }

    @Test func aGzippedFeedBelowTheLimitImports() async throws {
        let fx = try await ExternalEPGFixture()
        let packed = try epgGzip(Data(xml.xmltv(count: 4).utf8))
        let refresher = fx.refresher { _, _ in try xml.downloaded(data: packed) }
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .updated(count: 4, truncated: false))
    }

    @Test func noTemporaryFileSurvivesARefresh() async throws {
        let fx = try await ExternalEPGFixture()
        let files = EPGFileBox()
        let refresher = fx.refresher { _, _ in
            let url = try xml.downloaded(xml.xmltv(count: 2))
            files.add(url)
            return url
        }
        _ = try await refresher.refreshEPGSource(entryID: fx.entryID)
        #expect(files.urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    // MARK: - Diagnose (Plan §8 Nr. 5)

    @Test func aRefreshWithAnAddressCarryingErrorLeavesOnlyTheWordInTheStore() async throws {
        let fx = try await ExternalEPGFixture()
        let secret = secretURL
        let refresher = fx.refresher { _, _ in
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: secret])
        }
        _ = try await refresher.refreshEPGSource(entryID: fx.entryID)

        let meta = try #require(try fx.meta(sourceID: fx.entryID))
        #expect(meta.lastProgrammeFailureRaw == "download")
        let stored = "\(meta.lastProgrammeFailureRaw ?? "") \(String(describing: meta.lastProgrammeAttemptID))"
        for part in ["GEHEIM123", "nutzer", "epg.example.test"] { #expect(!stored.contains(part)) }
    }

    // MARK: - Grenzen 9: Sendungen, Vorschau, Texte

    @Test func moreProgrammesThanTheLimitAreTruncatedAndFlaggedButTheRefreshSucceeds() async throws {
        let fx = try await ExternalEPGFixture()
        var limits = EPGExternalLimits.standard
        limits.programmeCount = 5
        let refresher = fx.refresher(limits: limits) { _, _ in try xml.downloaded(xml.xmltv(count: 9)) }

        let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 5, truncated: true))
        #expect(try await fx.titles(sourceID: fx.entryID).count == 5)
        let status = try await fx.status(sourceID: fx.entryID)
        #expect(status.failureWord == .truncated)
        #expect(status.refreshedAt != nil, "gekürzt ist ein gelungener Abruf")
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != nil)
    }

    @Test func exactlyTheLimitIsNotTruncated() async throws {
        let fx = try await ExternalEPGFixture()
        var limits = EPGExternalLimits.standard
        limits.programmeCount = 5
        let refresher = fx.refresher(limits: limits) { _, _ in try xml.downloaded(xml.xmltv(count: 5)) }
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .updated(count: 5, truncated: false))
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func aLaterCompleteRefreshRemovesTheTruncatedHint() async throws {
        let fx = try await ExternalEPGFixture()
        var small = EPGExternalLimits.standard
        small.programmeCount = 2
        _ = try await fx.refresher(limits: small) { _, _ in try xml.downloaded(xml.xmltv(count: 6)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .truncated)
        _ = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 6)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func programmesBeyondTheSevenDayPreviewAreDropped() async throws {
        let fx = try await ExternalEPGFixture()
        // Eine Sendung in 6 Tagen bleibt, eine in 8 Tagen entfällt; Vorschau ist je Lauf fest.
        var built = "<tv>"
        for (index, days) in [0.5, 6.0, 8.0, 30.0].enumerated() {
            let start = xml.now.addingTimeInterval(days * 86_400)
            let from = xml.xmltvDate(start), until = xml.xmltvDate(start.addingTimeInterval(600))
            built += "<programme start=\"\(from)\" stop=\"\(until)\" channel=\"ex.de\">"
            built += "<title>Tag \(index)</title></programme>"
        }
        let feed = built + "</tv>"
        let refresher = fx.refresher { _, _ in try xml.downloaded(feed) }

        let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 2, truncated: false), "die Vorschau kürzt nicht, sie lässt weg")
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Tag 0", "Tag 1"])
    }

    @Test func overlongTitlesAndDescriptionsAreClipped() async throws {
        let fx = try await ExternalEPGFixture()
        let feed = xml.xmltv(
            count: 1, title: { _ in String(repeating: "T", count: 900) },
            desc: { _ in String(repeating: "D", count: 12_000) }
        )
        var limits = EPGExternalLimits.standard
        #expect(limits.titleLength == 500 && limits.descriptionLength == 8_000)
        limits.titleLength = 500
        _ = try await fx.refresher(limits: limits) { _, _ in try xml.downloaded(feed) }
            .refreshEPGSource(entryID: fx.entryID)

        let row = try #require(try await fx.cache.programmes(sourceID: fx.entryID).first)
        #expect(row.title.count == 500)
        #expect(row.desc?.count == 8_000)
    }

    @Test func shortTextsAreKeptUntouched() async throws {
        let fx = try await ExternalEPGFixture()
        let feed = xml.xmltv(count: 1, title: { _ in "Kurz" }, desc: { _ in "Auch kurz" })
        _ = try await fx.refresher { _, _ in try xml.downloaded(feed) }.refreshEPGSource(entryID: fx.entryID)
        let row = try #require(try await fx.cache.programmes(sourceID: fx.entryID).first)
        #expect(row.title == "Kurz")
        #expect(row.desc == "Auch kurz")
    }

    @Test func providerFeedsAreNotLimited() async throws {
        // Anbieter-Feeds laufen unverändert: Weder Vorschau noch Textlänge gelten dort.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let playlist = UUID()
        try seedSource(sourceID: playlist, in: container)
        let feed = xml.xmltv(count: 1, offset: 30 * 86_400, title: { _ in String(repeating: "T", count: 900) })
        let url = try xml.downloaded(feed)
        defer { try? FileManager.default.removeItem(at: url) }

        _ = try await cache.replaceProgrammes(sourceID: playlist, streamingFromFeeds: [url])

        let row = try #require(try await cache.programmes(sourceID: playlist).first)
        #expect(row.title.count == 900)
    }
}

/// B-905 PR 2: die drei Ansatzpunkte der Auftragsprüfung und das Verhalten bei Abbruch und
/// gelöschter Quelle (Plan §7.2).
@Suite struct EPGSourceRefresherOrderTests {
    private let xml = EPGExternalFixtures.self

    // MARK: - Auftragsprüfung: drei Ansatzpunkte

    @Test func theOrderGuardIsAskedAtTheThreeHookPoints() async throws {
        let fx = try await ExternalEPGFixture()
        let recorder = RecordingOrderGuard()
        _ = try await fx.refresher(guard: recorder) { _, _ in try xml.downloaded(xml.xmltv(count: 1)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(recorder.recorded == [.attempt, .marker])

        let failing = RecordingOrderGuard()
        _ = try await fx.refresher(guard: failing) { _, _ in throw TransportFailure() }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(failing.recorded == [.attempt, .failureWord])
    }

    @Test func aDeniedAttemptNeitherReadsTheAddressNorWritesAnything() async throws {
        let fx = try await ExternalEPGFixture()
        let guardRef = RecordingOrderGuard()
        guardRef.deny(.attempt)
        let addressReads = EPGCallCounter()
        let refresher = EPGSourceRefresher(
            cache: fx.cache, loadAddress: { _ in addressReads.bump(); return fx.address },
            download: { _, _ in try xml.downloaded(xml.xmltv(count: 1)) }, orderGuard: guardRef
        )

        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .superseded)
        #expect(addressReads.value == 0, "die Adresse wird erst nach dem Anmelden gelesen")
        #expect(try fx.meta(sourceID: fx.entryID) == nil)
    }

    @Test func aMarkerCheckThatSaysNoDiscardsTheGenerationAndKeepsTheOldState() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 2, titlePrefix: "Alt")) }
            .refreshEPGSource(entryID: fx.entryID)
        let markerBefore = try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration
        let denying = RecordingOrderGuard()
        denying.deny(.marker)

        let outcome = try await fx.refresher(guard: denying) { _, _ in try xml.downloaded(xml.xmltv(count: 5, titlePrefix: "Neu")) }
            .refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == markerBefore)
        #expect(try fx.rowCount(sourceID: fx.entryID) == 2, "die Staging-Zeilen sind verworfen")
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil, "überholt ist kein Fehler")
    }

    @Test func aFailureWordCheckThatSaysNoLeavesTheWordUnwritten() async throws {
        let fx = try await ExternalEPGFixture()
        let denying = RecordingOrderGuard()
        denying.deny(.failureWord)
        let outcome = try await fx.refresher(guard: denying) { _, _ in throw TransportFailure() }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(outcome == .superseded)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    // MARK: - Abbruch und gelöschte Quelle

    @Test func cancellationNeverWritesAFailureWord() async throws {
        let fx = try await ExternalEPGFixture()
        let started = EPGSignal()
        let refresher = fx.refresher { _, _ in
            started.fire()
            try await Task.sleep(for: .seconds(30))
            throw EPGExternalDownloadError.transport(-1)
        }
        let task = Task { try await refresher.refreshEPGSource(entryID: fx.entryID) }
        await started.wait()
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func aCancelledDownloadThatSurfacesAsURLErrorWritesNoWordEither() async throws {
        let fx = try await ExternalEPGFixture()
        let refresher = fx.refresher { _, _ in throw URLError(.cancelled) }
        await #expect(throws: CancellationError.self) {
            _ = try await refresher.refreshEPGSource(entryID: fx.entryID)
        }
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func aSourceDeletedDuringTheDownloadWritesNeitherDataNorWord() async throws {
        let fx = try await ExternalEPGFixture()
        let refresher = fx.refresher { _, _ in
            try await fx.device.repository.delete(entryID: fx.entryID)
            return try xml.downloaded(xml.xmltv(count: 3))
        }

        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .superseded)
        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func anUnknownSourceIsSupersededWithoutTrace() async throws {
        let fx = try await ExternalEPGFixture()
        let stranger = UUID()
        let outcome = try await fx.refresher { _, _ in try xml.downloaded(xml.xmltv(count: 1)) }
            .refreshEPGSource(entryID: stranger)
        #expect(outcome == .superseded)
        #expect(try fx.meta(sourceID: stranger) == nil)
    }
}

// MARK: - Hilfen

final class EPGCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

final class EPGLimitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    func set(_ value: Int) { lock.withLock { stored = value } }
    var value: Int? { lock.withLock { stored } }
}

final class EPGFileBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func add(_ url: URL) { lock.withLock { stored.append(url) } }
    var urls: [URL] { lock.withLock { stored } }
}

/// Ein einmaliges Signal zwischen zwei Tasks.
final class EPGSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?
    func fire() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            fired = true
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume()
    }
    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadyFired = lock.withLock { () -> Bool in
                if fired { return true }
                waiter = continuation
                return false
            }
            if alreadyFired { continuation.resume() }
        }
    }
}

/// Packt `payload` als gzip (RFC 1952): Kopf, rohes Deflate aus `Compression`, echte Prüfsumme —
/// dasselbe Muster wie `EPGFeedUnpackerTests`, ohne Fremdbibliothek.
func epgGzip(_ payload: Data) throws -> Data {
    let deflated = try (payload as NSData).compressed(using: .zlib) as Data
    var archive = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03])
    archive.append(deflated)
    var checksum = EPGFeedUnpacker.CRC32()
    checksum.update(payload)
    var crc = checksum.value.littleEndian
    withUnsafeBytes(of: &crc) { archive.append(contentsOf: $0) }
    var size = UInt32(truncatingIfNeeded: payload.count).littleEndian
    withUnsafeBytes(of: &size) { archive.append(contentsOf: $0) }
    return archive
}
