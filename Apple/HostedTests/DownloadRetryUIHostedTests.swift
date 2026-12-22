import Foundation
import os
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync
import Testing
import IPTVDownloads
@testable import IPTVPlayer_iOS

/// B-721: Der Dialog ist ein eigener Abzweig zwischen sichtbarem Knopf und Coordinator. Seine
/// beiden Ausgänge müssen eindeutig bleiben, damit „abgebrochen" nicht wie „Retry wirkungslos"
/// aussieht und eine Bestätigung nicht zusätzlich als Abbruch gezählt wird.
@MainActor
@Suite struct RetryPromptDiagnosticsHostedTests {
    @Test func cancellationRecordsDismissalWithoutStarting() {
        let state = DownloadPromptState()
        var starts = 0
        var dismissals = 0

        state.handle(.askCellular(expectedByteCount: nil)) { _ in
            starts += 1
        } onDismiss: {
            dismissals += 1
        }
        state.dismiss()
        state.dismiss()

        #expect(starts == 0)
        #expect(dismissals == 1)
    }

    @Test func confirmationStartsWithoutRecordingDismissal() {
        let state = DownloadPromptState()
        var starts = 0
        var dismissals = 0

        state.handle(.askCellular(expectedByteCount: nil)) { _ in
            starts += 1
        } onDismiss: {
            dismissals += 1
        }
        state.confirm(allowsCellular: false)

        #expect(starts == 1)
        #expect(dismissals == 0)
    }
}

@Suite struct DownloadRetryUIControllerHostedTests {
    @MainActor
    @Test("B-721: Die UI hält Seed-Fehler, Abbruch und bestätigten Retry auseinander")
    func retryDiagnosticSequence() async throws {
        let traceIDs = [UUID(), UUID(), UUID()]
        let spy = RetryDiagnosticsSpy(traceIDs: traceIDs)
        let enqueueCount = OSAllocatedUnfairLock(initialState: 0)
        let receivedCellular = OSAllocatedUnfairLock(initialState: [Bool]())
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable },
            releaseLease: { _ in },
            enqueue: { _ in enqueueCount.withLock { $0 += 1 }; return nil },
            retryDownload: { id, allowsCellular, traceID in
                receivedCellular.withLock { $0.append(allowsCellular) }
                return await spy.retry(id: id, traceID: traceID)
            },
            beginRetryTrace: { snapshot in await spy.begin(snapshot) },
            recordRetryTrace: { traceID, event in await spy.record(traceID: traceID, event: event) },
            networkClass: { .expensive }
        )

        #expect(await controller.prepareRetry(for: snapshot(hasSource: false)) == nil)

        let dismissed = try #require(await controller.prepareRetry(for: snapshot(hasSource: true)))
        #expect(dismissed.prompt == .askCellular(expectedByteCount: nil))
        await controller.dismissRetry(dismissed)

        let confirmed = try #require(await controller.prepareRetry(for: snapshot(hasSource: true)))
        #expect(await controller.confirmRetry(confirmed, allowsCellular: true) == .done)
        #expect(enqueueCount.withLock { $0 } == 0, "Atomarer Retry ruft enqueue nicht mehr separat auf")
        #expect(receivedCellular.withLock { $0 } == [true])

        #expect(await spy.events == [
            .init(traceID: traceIDs[0], event: .seedUnavailable),
            .init(traceID: traceIDs[1], event: .promptPrepared(.askForCellular)),
            .init(traceID: traceIDs[1], event: .promptDismissed),
            .init(traceID: traceIDs[2], event: .promptPrepared(.askForCellular)),
            .init(traceID: traceIDs[2], event: .promptConfirmed),
            .init(traceID: traceIDs[2], event: .coordinatorReturned(.done))
        ])
        #expect(await spy.retries == [.init(rowID: confirmed.rowID, traceID: traceIDs[2])])
    }

    @MainActor
    private func snapshot(hasSource: Bool) -> DownloadSnapshot {
        let rowID = UUID()
        let download = OfflineDownload(
            streamID: "stream", sourceID: UUID(), kind: .vod, displayTitle: "Titel"
        )
        download.id = rowID
        if hasSource == false {
            download.sourceID = nil
        }
        let attempt = DownloadAttempt(downloadID: rowID, status: .failed, failureReason: .timedOut)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }
}

/// Eine Serienauswertung liest den Download-Bestand **konstant oft**, nicht je Folge.
///
/// Verbraucher-Ebene: Episodenzeilen, Staffelplan, `hasDownloadRows` und Artwork-Schlüssel teilen
/// sich eine `SeriesDownloadSupport.Snapshots`. Gezählt wird über die Messnaht `onFetch`.
@MainActor
@Suite struct SeriesDownloadEvaluationFetchHostedTests {

    private struct Fixture {
        let support: SeriesDownloadSupport
        let visible: [SeriesEpisodePresentation]
        let sourceID: UUID
        /// Hält den Container am Leben — ohne ihn verlieren die Zeilen ihren Kontext.
        let container: ModelContainer
    }

    private func makeSupport(episodes: Int, downloads: Int) throws -> Fixture {
        let schema = Schema([OfflineDownload.self, DownloadAttempt.self])
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
            )
        )
        let context = container.mainContext
        let sourceID = UUID()
        for index in 0..<downloads {
            let download = OfflineDownload(
                streamID: "ep-\(index)", sourceID: sourceID, kind: .series, displayTitle: "Folge"
            )
            let attempt = DownloadAttempt(downloadID: download.id, status: .failed)
            context.insert(download)
            attempt.download = download
            download.attempts.append(attempt)
            download.currentAttemptID = attempt.attemptID
        }
        try context.save()
        let rows = try context.fetch(FetchDescriptor<OfflineDownload>())
        let visible = (0..<episodes).map { index in
            SeriesEpisodePresentation(
                episode: .init(
                    streamID: "ep-\(index)", seasonLabel: "1", seasonNumber: 1,
                    episodeLabel: "\(index)", episodeNumber: index
                ),
                title: "Folge \(index)", imageURL: nil, durationText: nil, plot: nil,
                isFinished: false, progressFraction: nil, remainingText: nil, isLatest: false
            )
        }
        let support = SeriesDownloadSupport(rows: rows, sourceID: sourceID, networkClass: nil)
        return Fixture(support: support, visible: visible, sourceID: sourceID, container: container)
    }

    /// Alle Verbraucher einer Auswertung über einer gemeinsamen Zuordnung.
    private func evaluate(
        _ support: SeriesDownloadSupport, _ visible: [SeriesEpisodePresentation],
        sourceID: UUID, fetches: inout Int
    ) -> Int {
        var count = 0
        let snapshots = support.snapshots { count += 1 }
        let rowsFound = visible.compactMap { snapshots.snapshot(forStreamID: $0.episode.streamID) }
        _ = support.seasonPlan(visible: visible, canStartNewAttempt: true, snapshots: snapshots)
        _ = support.hasDownloadRows(for: visible, snapshots: snapshots)
        _ = support.artworkBackfillKey(
            scope: support.artworkBackfillScope(seriesTitle: "S", episodeStreamIDs: []),
            artworkPolicy: "p", snapshots: snapshots
        )
        fetches = count
        return rowsFound.count
    }

    @Test func fetchCountDoesNotGrowWithEpisodesOrDownloads() throws {
        var small = 0
        var large = 0
        let first = try makeSupport(episodes: 3, downloads: 3)
        #expect(evaluate(first.support, first.visible, sourceID: first.sourceID, fetches: &small) == 3)
        let second = try makeSupport(episodes: 60, downloads: 80)
        #expect(evaluate(second.support, second.visible, sourceID: second.sourceID, fetches: &large) == 60)
        #expect(small == 2)
        #expect(large == 2)
    }

    /// Der alte Weg je Folge wächst mit E — der Vergleich, der den Test rot macht, wenn jemand
    /// wieder je Episode liest.
    @Test func theLegacyPerEpisodePathGrowsWithEpisodes() throws {
        let fixture = try makeSupport(episodes: 20, downloads: 20)
        let support = fixture.support
        var fetches = 0
        for item in fixture.visible {
            _ = support.snapshots { fetches += 1 }.snapshot(forStreamID: item.episode.streamID)
        }
        #expect(fetches == 40)
    }
}

private actor RetryDiagnosticsSpy {
    struct Event: Equatable, Sendable {
        let traceID: UUID
        let event: DownloadRetryTraceEventKind
    }

    struct Retry: Equatable, Sendable {
        let rowID: UUID
        let traceID: UUID?
    }

    private var traceIDs: [UUID]
    private(set) var events: [Event] = []
    private(set) var retries: [Retry] = []

    init(traceIDs: [UUID]) {
        self.traceIDs = traceIDs
    }

    func begin(_ snapshot: DownloadSnapshot) -> UUID? {
        guard traceIDs.isEmpty == false else { return nil }
        return traceIDs.removeFirst()
    }

    func record(traceID: UUID, event: DownloadRetryTraceEventKind) {
        events.append(Event(traceID: traceID, event: event))
    }

    func retry(id: UUID, traceID: UUID?) -> DownloadActionOutcome {
        retries.append(Retry(rowID: id, traceID: traceID))
        return .done
    }
}

/// B-859: Der einmalige Kontohinweis ist Teil der gemeinsamen Startfreigabe — nach jeder nötigen
/// Netzfreigabe, vor dem Einreihen, und der Merker wird erst verbraucht, wenn der Hinweis erscheint.
@MainActor
@Suite struct ConnectionNoticeStartApprovalHostedTests {
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { await Task.yield() }
    }

    @Test func aDirectStartShowsTheNoticeBeforeEnqueueing() async {
        let state = DownloadPromptState()
        var starts: [Bool] = []
        let acknowledged = OSAllocatedUnfairLock(initialState: 0)

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck {
                ConnectionNoticeTicket { acknowledged.withLock { $0 += 1 } }
            }
        ) { starts.append($0) }
        await settle { state.kind != nil }

        #expect(state.kind == .connectionNotice(allowsCellular: false))
        #expect(starts.isEmpty, "Erst der Hinweis, dann das Einreihen.")
        #expect(acknowledged.withLock { $0 } == 0, "Erst bei Bestätigung wird der Merker verbraucht.")
        state.acknowledgeConnectionNotice()
        #expect(acknowledged.withLock { $0 } == 1)
        #expect(starts == [false])
    }

    @Test func aConfirmedCellularPromptStillShowsTheNoticeBeforeEnqueueing() async {
        let state = DownloadPromptState()
        var starts: [Bool] = []
        let acknowledged = OSAllocatedUnfairLock(initialState: 0)

        state.handle(
            .askCellular(expectedByteCount: nil),
            connectionNotice: ConnectionNoticeCheck {
                ConnectionNoticeTicket { acknowledged.withLock { $0 += 1 } }
            }
        ) { starts.append($0) }
        #expect(state.kind == .cellular(expectedByteCount: nil))
        state.confirm(allowsCellular: false)
        await settle { state.kind == .connectionNotice(allowsCellular: false) }

        #expect(state.kind == .connectionNotice(allowsCellular: false))
        #expect(starts.isEmpty)
        #expect(acknowledged.withLock { $0 } == 0)
        state.acknowledgeConnectionNotice()
        #expect(acknowledged.withLock { $0 } == 1)
        #expect(starts == [false])
    }

    @Test func noNoticeNeededStartsImmediately() async {
        let state = DownloadPromptState()
        var starts: [Bool] = []

        state.handle(.start(allowsCellular: true), connectionNotice: ConnectionNoticeCheck { nil }) { starts.append($0) }
        await settle { !starts.isEmpty }

        #expect(starts == [true])
        #expect(state.kind == nil)
    }

    @Test func aDismissedCellularPromptDoesNotConsumeTheNotice() async {
        let state = DownloadPromptState()
        var asked = 0

        state.handle(
            .askCellular(expectedByteCount: nil),
            connectionNotice: ConnectionNoticeCheck { asked += 1; return ConnectionNoticeTicket() }
        ) { _ in }
        state.dismiss()
        await settle { false }

        #expect(asked == 0, "Der Merker wird nur beim tatsächlichen Anzeigen verbraucht.")
    }

    @Test func aSeasonStartShowsTheNoticeAfterConfirmingAndBeforeEnqueueing() async {
        let state = SeasonDownloadPromptState()
        var started = 0
        let acknowledged = OSAllocatedUnfairLock(initialState: 0)

        state.presentStart(
            count: 3, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck {
                ConnectionNoticeTicket { acknowledged.withLock { $0 += 1 } }
            }
        ) { started += 1 }
        state.confirm()
        await settle { state.notice != nil }

        #expect(state.notice != nil)
        #expect(started == 0)
        #expect(acknowledged.withLock { $0 } == 0)
        state.dismissNotice()
        #expect(acknowledged.withLock { $0 } == 1)
        #expect(started == 1)
    }

    @Test func aSeasonStartWithoutNoticeRunsRightAfterConfirming() async {
        let state = SeasonDownloadPromptState()
        var started = 0

        state.presentStart(
            count: 3, isNumberedSeason: true, mode: .wifi, connectionNotice: ConnectionNoticeCheck { nil }
        ) { started += 1 }
        state.confirm()
        await settle { started > 0 }

        #expect(started == 1)
        #expect(state.notice == nil)
    }

    @Test func playlistAndXtreamTwinsShareTheNoticeFlag() async throws {
        let account = "hosted-test-konto-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "connectionNoticeShown.\(account)") }
        let playlist = UUID()
        let xtream = UUID()
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            assess: { _ in
                PlaybackStartAssessment(limit: .single(account: account), ownHoldCount: 0, transfer: nil)
            }
        )

        let ticket = try #require(await controller.prepareConnectionNotice(forSource: playlist))
        // Vor der Bestätigung bleibt der Hinweis für beide Fassungen offen.
        #expect(await controller.prepareConnectionNotice(forSource: xtream) != nil)
        ticket.acknowledge()
        #expect(await controller.prepareConnectionNotice(forSource: xtream) == nil)
        #expect(await controller.prepareConnectionNotice(forSource: playlist) == nil)
    }

    /// iPad-Befund 2026-11-06: Der Hinweis steht vor dem Einreihen. Fragte er die auffrischende
    /// Startauskunft, wartete jeder Download-Tap auf den Anbieter — bis zu fünf Sekunden.
    @Test func theNoticeReadsTheStoredAccountWithoutTheRefreshingAssessment() async {
        let account = "hosted-test-konto-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "connectionNoticeShown.\(account)") }
        let assessCalls = OSAllocatedUnfairLock(initialState: 0)
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            assess: { _ in
                assessCalls.withLock { $0 += 1 }
                return PlaybackStartAssessment(limit: .multiple, ownHoldCount: 0, transfer: nil)
            },
            noticeAccount: { _ in account }
        )

        #expect(await controller.prepareConnectionNotice(forSource: UUID()) != nil)
        #expect(assessCalls.withLock { $0 } == 0)
    }

    @Test func otherLimitsNeverShowTheNotice() async {
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            assess: { _ in PlaybackStartAssessment(limit: .multiple, ownHoldCount: 0, transfer: nil) }
        )
        #expect(await controller.prepareConnectionNotice(forSource: UUID()) == nil)
    }
}

/// B-859 / B-967: Die Zeile einer wegen der eigenen Wiedergabe zurückgestellten Zeile unterscheidet
/// ehrlich nach gespeichertem Byte-Stand — bei 0 Bytes (frisch geparkt oder nicht fortsetzbar)
/// wartet sie neutral, bis die Wiedergabe endet.
@MainActor
@Suite struct OwnPlaybackRowStateHostedTests {
    private func rowState(persisted: Int64, live: Int64) -> DownloadStatusPresentation.RowState {
        DownloadStatusPresentation.rowState(
            status: .suspended, allowsCellular: false, cellularStalled: false,
            networkClass: .unrestricted, byteCount: live, suspensionReason: .ownPlayback,
            persistedByteCount: persisted
        )
    }

    @Test func aResumableSuspensionIsPaused() {
        let state = rowState(persisted: 4_000, live: 4_000)
        #expect(state.spokenTitle == String(localized: "Pausiert, bis die Wiedergabe endet"))
        #expect(state.title == LocalizedStringKey(String(localized: "Pausiert, bis die Wiedergabe endet")))
    }

    @Test func aSuspensionWithoutKeptBytesWaitsUntilPlaybackEnds() {
        let state = rowState(persisted: 0, live: 0)
        #expect(state.spokenTitle == String(localized: "Wartet, bis die Wiedergabe endet"))
        #expect(state.title == LocalizedStringKey(String(localized: "Wartet, bis die Wiedergabe endet")))
    }

    @Test func aStaleLiveCountDoesNotMakeItLookResumable() {
        // Ein alter Live-Eintrag zeigt noch eine Zahl, der gespeicherte Stand ist 0.
        let state = rowState(persisted: 0, live: 9_000)
        #expect(state.spokenTitle == String(localized: "Wartet, bis die Wiedergabe endet"))
        #expect(state.title == LocalizedStringKey(String(localized: "Wartet, bis die Wiedergabe endet")))
    }
}

/// B-860: Eine Zeile, die auf ein anderes eigenes Gerät wartet, nennt es — der Name kommt zur
/// Laufzeit, fehlt er, steht die neutrale Fassung.
@Suite struct RemoteDeviceRowStateHostedTests {
    private static let device = "iPad"

    private func state(
        _ status: DownloadStatus, reason: DownloadSuspensionReason? = nil,
        persisted: Int64 = 4_000, device: String?
    ) -> String {
        DownloadStatusPresentation.rowState(
            status: status, allowsCellular: false, cellularStalled: false,
            networkClass: .unrestricted, byteCount: persisted, suspensionReason: reason,
            persistedByteCount: persisted, blockingDevice: device
        ).spokenTitle
    }

    @Test func aQueuedRowBlockedByADeviceNamesIt() {
        #expect(
            state(.queued, persisted: 0, device: Self.device)
                == String(localized: "Wartet, \(String(Self.device)) nutzt den Zugang")
        )
    }

    @Test func aQueuedRowWithoutABlockingDeviceStaysQueued() {
        #expect(state(.queued, persisted: 0, device: nil) == String(localized: "In der Warteschlange"))
    }

    @Test func aSuspendedRowKeepingItsBytesIsPausedAndNamesTheDevice() {
        #expect(
            state(.suspended, reason: .remoteDevice, device: Self.device)
                == String(localized: "Pausiert, \(String(Self.device)) nutzt den Zugang")
        )
    }

    @Test func aSuspendedRowWithoutBytesIsHonestAboutRestarting() {
        #expect(
            state(.suspended, reason: .remoteDevice, persisted: 0, device: Self.device)
                == String(localized: "Abgebrochen, startet neu, wenn \(String(Self.device)) den Zugang freigibt")
        )
    }

    @Test func withoutANameTheTextStaysNeutral() {
        #expect(
            state(.suspended, reason: .remoteDevice, device: nil)
                == String(localized: "Pausiert, ein anderes Gerät nutzt den Zugang")
        )
        #expect(
            state(.suspended, reason: .remoteDevice, persisted: 0, device: nil)
                == String(localized: "Abgebrochen, startet neu, wenn ein anderes Gerät den Zugang freigibt")
        )
    }
}
