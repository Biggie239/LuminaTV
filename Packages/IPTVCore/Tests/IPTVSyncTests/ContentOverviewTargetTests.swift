import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-906 PR E: Die Ansicht setzt ihren Bereich sofort, den Auftrag aber erst in einem späteren Task.
/// Jede Lesestelle und jede Aktion der Ansicht fragt deshalb mit ihrem **Ziel** (`ContentOverviewStore.Target`); ein
/// Stand, der nicht dazu gehört, erscheint nicht und lässt nichts schreiben. Die Tests halten den neuen Load an (Leser
/// angehalten) und prüfen jeden Weg: Zeilen (T1), Zahlen und Sammelknöpfe (T5), Schloss (T6), veraltete Sperren (T9).
@MainActor
@Suite struct ContentOverviewTargetTests {
    private typealias Job = ContentOverviewStore.Job
    private typealias Target = ContentOverviewStore.Target
    private typealias Rig = OverviewStoreRig
    private let source = UUID()

    private var liveTarget: Target { Target(sourceID: source, kind: .live) }
    private var vodTarget: Target { Target(sourceID: source, kind: .vod) }

    private func job(_ kind: ChannelKind) -> Job { Job(sourceID: source, kind: kind, epoch: .off) }

    private func liveRow(_ title: String, hidden: Bool = false) -> ContentOverviewRow {
        ContentOverviewRow(
            key: OverviewFixture.key(source, title, .live), channelCount: 5, isHidden: hidden, lockState: .none
        )
    }

    /// LiveTV ist vollständig geladen (zwei Zeilen, eine ausgeblendet, eine veraltete Sperre).
    private func settledLive(_ rig: Rig) async -> [ContentOverviewRow] {
        let rows = [liveRow("Sport"), liveRow("Nachrichten", hidden: true)]
        let stale = OverviewFixture.key(source, "Alt", .live)
        await rig.reader.autoReply(ContentOverviewListing(
            rows: rows, offset: 0, totalCount: 2, hiddenCount: 1, staleLockedGroups: [stale]
        ))
        await rig.store.load(job(.live))
        await rig.reader.autoReply(nil)
        return rows
    }

    /// Alles, was die Ansicht für ein Ziel liest: leer, wenn der Stand nicht dazu gehört.
    private func assertNothingShown(_ rig: Rig, for target: Target) {
        #expect(!rig.store.matches(target))
        #expect(rig.store.rows(for: target).isEmpty)
        #expect(rig.store.totalCount(for: target) == 0)
        #expect(rig.store.hiddenCount(for: target) == 0)
        #expect(rig.store.staleLockedGroups(for: target).isEmpty)
        #expect(!rig.store.hasMore(for: target))
        #expect(!rig.store.isProvisional(for: target))
        #expect(!rig.store.allowsWriting(for: target))
    }

    /// Jede Aktion der Ansicht mit dem alten Zeilenschlüssel und dem neuen Ziel: null Schreibaufrufe.
    private func assertNoActionWrites(_ rig: Rig, row: ContentOverviewRow, target: Target) async {
        await rig.store.setHidden(true, for: row, expecting: target)
        await rig.store.closeLock(row, expecting: target)
        await rig.store.openLock(row, expecting: target)
        // „Entfernen“ einer veralteten Sperre: der alte Knopf-Callback schreibt nichts.
        await rig.store.removeStaleLock(OverviewFixture.key(source, "Alt", .live), expecting: target)
        #expect(await rig.store.bulkConfirmation(hides: true, expecting: target) == nil)
        #expect(await rig.store.bulkConfirmation(hides: false, expecting: target) == nil)
        #expect(await rig.writer.singles.isEmpty)
        #expect(await rig.writer.bulks.isEmpty)
        #expect(rig.locking.closed.isEmpty)
        #expect(rig.locking.opened.isEmpty)
        #expect(rig.locking.removed.isEmpty)
    }

    @Test func beforeTheNewJobIsReportedTheOldKindShowsNothingForTheNewTarget() async throws {
        let rig = Rig()
        let rows = await settledLive(rig)
        // Die Ansicht hat „Filme“ gewählt, `.task(id:)` hat den Auftrag noch nicht gemeldet.
        assertNothingShown(rig, for: vodTarget)
        await assertNoActionWrites(rig, row: rows[0], target: vodTarget)
        // Gegenprobe: Für das Ziel, zu dem der Stand gehört, bleibt alles stehen und erlaubt.
        #expect(rig.store.matches(liveTarget))
        #expect(rig.store.rows(for: liveTarget) == rows)
        #expect(rig.store.staleLockedGroups(for: liveTarget).count == 1)
        #expect(rig.store.allowsWriting(for: liveTarget))
    }

    @Test func aHeldNewLoadKeepsEverythingOfTheOldKindOutOfTheNewTarget() async throws {
        let rig = Rig()
        let rows = await settledLive(rig)
        let load = Task { await rig.store.load(job(.vod)) }
        await rig.reader.waitForCalls(2)
        // Der neue Load ist angehalten, die erste Auswertung der Ansicht läuft jetzt.
        assertNothingShown(rig, for: vodTarget)
        await assertNoActionWrites(rig, row: rows[0], target: vodTarget)
        // Antwortet der neue Load, erscheint der neue Bereich — und nur er.
        let vod = ContentOverviewRow(
            key: OverviewFixture.key(source, "Kino"), channelCount: 3, isHidden: false, lockState: .none
        )
        await rig.reader.reply(1, ContentOverviewListing(rows: [vod], offset: 0, totalCount: 1, hiddenCount: 0))
        await load.value
        #expect(rig.store.rows(for: vodTarget) == [vod])
        #expect(rig.store.allowsWriting(for: vodTarget))
        assertNothingShownLive(rig)
        // Der alte Zeilenschlüssel aus LiveTV schreibt auch jetzt nichts (er gehört nicht zum Stand).
        await rig.store.setHidden(true, for: rows[0], expecting: vodTarget)
        #expect(await rig.writer.singles.isEmpty)
    }

    private func assertNothingShownLive(_ rig: Rig) {
        #expect(!rig.store.matches(liveTarget))
        #expect(rig.store.rows(for: liveTarget).isEmpty)
    }

    @Test func aSourceSwitchBeforeTheNewJobShowsNothingForTheNewSource() async throws {
        let rig = Rig()
        _ = await settledLive(rig)
        // Gleicher Bereich, andere Quelle: derselbe Übergang, derselbe Schutz.
        assertNothingShown(rig, for: Target(sourceID: UUID(), kind: .live))
        assertNothingShown(rig, for: Target(sourceID: nil, kind: .live))
    }

    @Test func aMatchingTargetStillWritesThroughTheNormalPath() async throws {
        let rig = Rig()
        let rows = await settledLive(rig)
        await rig.store.setHidden(true, for: rows[0], expecting: liveTarget)
        #expect(await rig.writer.singles.count == 1)
        await rig.store.closeLock(rows[0], expecting: liveTarget)
        #expect(rig.locking.closed.count == 1)
        // Gegenprobe zum Entfernen: passendes Ziel und noch gültiger Eintrag schreiben; ein Eintrag, den die Liste
        // nicht (mehr) trägt, schreibt nichts.
        await rig.store.removeStaleLock(OverviewFixture.key(source, "Alt", .live), expecting: liveTarget)
        #expect(rig.locking.removed == [OverviewFixture.key(source, "Alt", .live)])
        await rig.store.removeStaleLock(OverviewFixture.key(source, "Unbekannt", .live), expecting: liveTarget)
        #expect(rig.locking.removed.count == 1)
    }

    @Test func aStaleRemovalIsBoundToTheEntryTheSourceAndTheKindAtTheStartOfTheWrite() async throws {
        let rig = Rig()
        _ = await settledLive(rig)
        let stale = OverviewFixture.key(source, "Alt", .live)
        // Anderer Bereich, andere Quelle, keine Quelle: nichts.
        await rig.store.removeStaleLock(stale, expecting: vodTarget)
        await rig.store.removeStaleLock(stale, expecting: Target(sourceID: UUID(), kind: .live))
        await rig.store.removeStaleLock(stale, expecting: Target(sourceID: nil, kind: .live))
        #expect(rig.locking.removed.isEmpty)
        // Der Auftrag wechselt zwischen Tippen und Schreiben (Leser angehalten): ebenfalls nichts.
        let load = Task { await rig.store.load(job(.vod)) }
        await rig.reader.waitForCalls(2)
        await rig.store.removeStaleLock(stale, expecting: liveTarget)
        #expect(rig.locking.removed.isEmpty)
        await rig.reader.reply(1, ContentOverviewListing(rows: [], offset: 0, totalCount: 0, hiddenCount: 0))
        await load.value
    }

    @Test func aFailedStaleRemovalIsReportedOnlyInItsOwnSession() async throws {
        let rig = Rig()
        _ = await settledLive(rig)
        rig.locking.removeResult = false
        let stale = OverviewFixture.key(source, "Alt", .live)
        // Die Sitzung wechselt während des Schreibens: Die späte Meldung kehrt nie in die neue Sitzung zurück.
        rig.locking.onWrite = { rig.locking.sessionEpoch += 1 }
        await rig.store.removeStaleLock(stale, expecting: liveTarget)
        #expect(rig.store.actionFailure == nil)
        // Gleiche Sitzung: Die Meldung erscheint.
        rig.locking.onWrite = nil
        await rig.store.removeStaleLock(stale, expecting: liveTarget)
        #expect(rig.store.actionFailure == .lockNotSaved)
    }
}
