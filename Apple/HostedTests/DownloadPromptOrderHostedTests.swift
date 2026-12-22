import Foundation
import IPTVDownloads
import os
import Testing
@testable import IPTVPlayer_iOS

/// B-933 PR 3: Dialog-Ordnung und kontogebundener Verbindungshinweis.
///
/// Belegt, dass:
/// 1. ein entwerteter Dialog (Fassungs-/Seitenwechsel oder `invalidate()`) den einmaligen
///    Kontohinweis nie verbraucht;
/// 2. ein verspäteter Kontonachschlag keinen neueren Dialog derselben Seite überschreibt;
/// 3. „OK“ immer genau das zuvor abgefragte Konto markiert und nie ein anderes.
@MainActor
@Suite struct DownloadPromptOrderHostedTests {
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { await Task.yield() }
    }

    private func noticeKey(_ account: String) -> String {
        "connectionNoticeShown.\(account)"
    }

    @Test func invalidatedDialogDoesNotConsumeConnectionNotice() async {
        let account = "b933-p3-invalidate-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = DownloadPromptState()
        var starts: [Bool] = []
        let sourceID = UUID()

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { starts.append($0) }
        await settle { state.kind == .connectionNotice(allowsCellular: false) }

        state.invalidate()

        #expect(state.kind == nil)
        #expect(starts.isEmpty)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
        #expect(await controller.prepareConnectionNotice(forSource: sourceID) != nil)
    }

    @Test func lateLookupCannotOverwriteNewerDialogOnSamePage() async {
        let account = "b933-p3-late-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = DownloadPromptState()
        let sourceID = UUID()
        var firstStarts: [Bool] = []
        var secondStarts: [Bool] = []
        var lookupEntered = false
        var lookupContinuation: CheckedContinuation<Void, Never>?

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck {
                lookupEntered = true
                await withCheckedContinuation { lookupContinuation = $0 }
                return await controller.prepareConnectionNotice(forSource: sourceID)
            }
        ) { firstStarts.append($0) }
        await settle { lookupEntered }

        // Während der erste Kontonachschlag noch läuft, öffnet ein neuer Dialog auf derselben Seite.
        state.handle(.askCellular(expectedByteCount: 123_456)) { secondStarts.append($0) }
        #expect(state.kind == .cellular(expectedByteCount: 123_456))

        lookupContinuation?.resume()
        for _ in 0..<200 { await Task.yield() }

        #expect(state.kind == .cellular(expectedByteCount: 123_456))
        #expect(firstStarts.isEmpty)
        #expect(secondStarts.isEmpty)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }

    @Test func staleVisitBeforeLookupResolvesDoesNotShowDialogOrConsumeNotice() async {
        let account = "b933-p3-stale-visit-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = DownloadPromptState()
        let sourceID = UUID()
        var isCurrentVisit = true
        var starts: [Bool] = []
        var lookupEntered = false
        var lookupContinuation: CheckedContinuation<Void, Never>?

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck {
                lookupEntered = true
                await withCheckedContinuation { lookupContinuation = $0 }
                return await controller.prepareConnectionNotice(forSource: sourceID)
            },
            visit: DownloadPromptVisit { isCurrentVisit }
        ) { starts.append($0) }
        await settle { lookupEntered }

        isCurrentVisit = false
        lookupContinuation?.resume()
        for _ in 0..<200 { await Task.yield() }

        #expect(state.kind == nil)
        #expect(starts.isEmpty)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }

    @Test func acknowledgeMarksExactQueriedAccountEvenIfSourceSwitchesLater() async {
        let accountA = "b933-p3-account-a-\(UUID().uuidString)"
        let accountB = "b933-p3-account-b-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: noticeKey(accountA))
            UserDefaults.standard.removeObject(forKey: noticeKey(accountB))
        }
        let activeAccount = OSAllocatedUnfairLock(initialState: accountA)
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in activeAccount.withLock { $0 } }
        )
        let state = DownloadPromptState()
        let sourceID = UUID()
        var starts: [Bool] = []

        state.handle(
            .start(allowsCellular: true),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { starts.append($0) }
        await settle { state.kind == .connectionNotice(allowsCellular: true) }

        // Selbst wenn sich die Quelle danach auf ein anderes Konto auflöste, markiert „OK“ Konto A.
        activeAccount.withLock { $0 = accountB }
        state.acknowledgeConnectionNotice()

        #expect(starts == [true])
        #expect(UserDefaults.standard.bool(forKey: noticeKey(accountA)) == true)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(accountB)) == false)
    }

    @Test func acknowledgeAfterVisitInvalidationDoesNotMarkNoticeOrStart() async {
        let account = "b933-p3-ack-stale-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = DownloadPromptState()
        let sourceID = UUID()
        var isCurrentVisit = true
        var starts: [Bool] = []

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) },
            visit: DownloadPromptVisit { isCurrentVisit }
        ) { starts.append($0) }
        await settle { state.kind == .connectionNotice(allowsCellular: false) }

        isCurrentVisit = false
        state.acknowledgeConnectionNotice()

        #expect(state.kind == nil)
        #expect(starts.isEmpty)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }

    @Test func swiftUILoweringIsPresentedBeforeAcknowledgeStillAcknowledgesAndStarts() async {
        let account = "b933-p3-binding-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = DownloadPromptState()
        let sourceID = UUID()
        var starts: [Bool] = []

        state.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { starts.append($0) }
        await settle { state.kind == .connectionNotice(allowsCellular: false) }

        // SwiftUI senkt `isPresented` beim Tippen auf den Alert-Knopf teils vor dem Button-Handler ab.
        state.isPresented = false
        state.acknowledgeConnectionNotice()

        #expect(starts == [false])
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == true)
    }

    @Test func seasonPromptLateLookupCannotOverwriteNewerDialogOrConsumeNotice() async {
        let account = "b933-p3-season-late-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = SeasonDownloadPromptState()
        let sourceID = UUID()
        var started = 0
        var lookupEntered = false
        var lookupContinuation: CheckedContinuation<Void, Never>?

        state.presentStart(
            count: 3, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck {
                lookupEntered = true
                await withCheckedContinuation { lookupContinuation = $0 }
                return await controller.prepareConnectionNotice(forSource: sourceID)
            }
        ) { started += 1 }
        state.confirm()
        await settle { lookupEntered }

        // Ein neuer Staffel-Entfernen-Dialog verdrängt die laufende Kontonachfrage.
        state.presentRemoval(count: 2, isNumberedSeason: true) {}
        lookupContinuation?.resume()
        for _ in 0..<200 { await Task.yield() }

        #expect(state.notice == nil)
        #expect(started == 0)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }

    @Test func seasonPromptDismissNoticeAfterVisitInvalidationDoesNotMarkOrStart() async {
        let account = "b933-p3-season-stale-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = SeasonDownloadPromptState()
        let sourceID = UUID()
        var isCurrentVisit = true
        var started = 0

        state.presentStart(
            count: 2, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) },
            visit: DownloadPromptVisit { isCurrentVisit }
        ) { started += 1 }
        state.confirm()
        await settle { state.notice != nil }

        isCurrentVisit = false
        state.dismissNotice()

        #expect(state.notice == nil)
        #expect(started == 0)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }
}

extension DownloadPromptOrderHostedTests {
    @Test func seasonPromptInvalidatedDialogDoesNotConsumeConnectionNotice() async {
        let account = "b933-p3-season-inv-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = SeasonDownloadPromptState()
        let sourceID = UUID()
        var started = 0

        state.presentStart(
            count: 2, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { started += 1 }
        state.confirm()
        await settle { state.notice != nil }

        state.invalidate()

        #expect(state.notice == nil)
        #expect(started == 0)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
        #expect(await controller.prepareConnectionNotice(forSource: sourceID) != nil)
    }

    @Test func seasonPromptSwiftUILoweringIsNoticePresentedStillAcknowledgesAndStarts() async {
        let account = "b933-p3-season-binding-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let state = SeasonDownloadPromptState()
        let sourceID = UUID()
        var started = 0

        state.presentStart(
            count: 2, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { started += 1 }
        state.confirm()
        await settle { state.notice != nil }

        state.isNoticePresented = false
        state.dismissNotice()

        #expect(started == 1)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == true)
    }

    @Test func confirmAfterVisitInvalidationDoesNotStartOrConsumeNotice() async {
        let account = "b933-p3-confirm-stale-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let lookups = OSAllocatedUnfairLock(initialState: 0)
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in
                lookups.withLock { $0 += 1 }
                return account
            }
        )
        let sourceID = UUID()
        var isCurrentVisit = true
        var starts: [Bool] = []
        let single = DownloadPromptState()

        single.handle(
            .askCellular(expectedByteCount: 100),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) },
            visit: DownloadPromptVisit { isCurrentVisit }
        ) { starts.append($0) }
        isCurrentVisit = false
        single.confirm(allowsCellular: false)
        for _ in 0..<50 { await Task.yield() }

        #expect(single.kind == nil)
        #expect(starts.isEmpty)
        #expect(lookups.withLock { $0 } == 0)

        var seasonValid = true
        var seasonStarts = 0
        let season = SeasonDownloadPromptState()
        season.presentStart(
            count: 3, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) },
            visit: DownloadPromptVisit { seasonValid }
        ) { seasonStarts += 1 }
        seasonValid = false
        season.confirm()
        for _ in 0..<50 { await Task.yield() }

        #expect(season.kind == nil)
        #expect(season.notice == nil)
        #expect(seasonStarts == 0)
        #expect(lookups.withLock { $0 } == 0)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }

    @Test func disappearedViewRejectsLatePromptsAndNotices() async {
        let account = "b933-p3-disappear-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: noticeKey(account)) }
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            noticeAccount: { _ in account }
        )
        let sourceID = UUID()
        let single = DownloadPromptState()
        var starts: [Bool] = []

        single.viewDidDisappear()
        single.handle(
            .start(allowsCellular: false),
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { starts.append($0) }
        single.showRemovalRejected()
        for _ in 0..<50 { await Task.yield() }

        #expect(single.kind == nil)
        #expect(starts.isEmpty)

        let season = SeasonDownloadPromptState()
        var seasonStarts = 0
        season.viewDidDisappear()
        season.presentStart(
            count: 2, isNumberedSeason: true, mode: .wifi,
            connectionNotice: ConnectionNoticeCheck { await controller.prepareConnectionNotice(forSource: sourceID) }
        ) { seasonStarts += 1 }
        season.showNotice("Spät")
        for _ in 0..<50 { await Task.yield() }

        #expect(season.kind == nil)
        #expect(season.notice == nil)
        #expect(seasonStarts == 0)
        #expect(UserDefaults.standard.bool(forKey: noticeKey(account)) == false)
    }
}
