import Foundation
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-905 PR 7b (Plan §25.7/§25.10):** Reine Regeln, Rail-Sichtbarkeit, Routen-Tor,
/// Detail-Aktionen (Altfeld, Anbieter, eigene Quellen), Fokusübergabe am Rand und nach Löschen,
/// Rail-Kurzwert und VoiceOver-Ansagefilter für Apple TV.
@Suite @MainActor struct EPGSourceTVRulesHostedTests {
    // MARK: - V-01 Schalter zu

    @Test func tvProgrammeAreaIsHiddenWhileTheBuildDoesNotOfferIt() {
        let closed = SettingsArea.offered(parentalControlOffered: true, epgSourcesOffered: false)
        #expect(!closed.contains(.tvProgramme), "Bei geschlossenem Schalter fehlt „TV-Programm“ in der Rail")
        #expect(closed.contains(.library), "B-908 P7-2: „Mediathek“ steht in jedem Build in der Rail")

        let open = SettingsArea.offered(parentalControlOffered: true, epgSourcesOffered: true)
        #expect(open.contains(.tvProgramme), "Bei offenem Schalter erscheint „TV-Programm“ in der Rail")
        let sourcesIndex = open.firstIndex(of: .sources)
        let tvIndex = open.firstIndex(of: .tvProgramme)
        #expect(sourcesIndex != nil && tvIndex == sourcesIndex.map { $0 + 1 }, "„TV-Programm“ steht direkt nach „Quellen“")
    }

    // MARK: - V-02 Jugendschutz-Tor

    @Test func tvProgrammeRoutesSitBehindTheSourcesGate() {
        #expect(TVSettingsRoute.tvProgrammeDetail(UUID()).sensitiveArea == .sourceManagement)
        #expect(TVSettingsRoute.tvProgrammeTransfer(UUID()).sensitiveArea == .sourceManagement)
    }

    // MARK: - V-03 iPhone-Quelle ohne lokale Adresse

    @Test func aSourceWithoutLocalAddressShowsMissing() {
        let entryID = UUID()
        let versionID = UUID()
        let create = EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 10), displayName: "Vom iPhone",
            addressVersionID: versionID, flag: true, sortIndex: 0
        )
        let snapshot = EPGSourceAddressSnapshot(localVersions: [entryID: []])
        let state = EPGSourceListState.build(sources: [], changes: [create], metas: [], addresses: snapshot)
        let row = state.ownRows.first
        #expect(row?.address == .missing)
        let status = row.flatMap { EPGSourceRowStatus.resolve(row: $0, run: nil) }
        #expect(status?.phase == .addressMissing, "Ohne lokale Fassung meldet die Karte „Adresse fehlt auf diesem Gerät“")
    }

    // MARK: - V-05 Schalter zeigt gespeicherten Stand

    @Test func theDetailToggleShowsTheStoredState() async {
        let row = makeRow(id: UUID(), kind: .own, isOn: true)
        let actions = EPGSourceTVRules.detailActions(for: row, ownRows: [row])
        #expect(actions.canToggle, "Eigene Quelle bietet den Schalter im Detail an")

        let session = EPGFormSession()
        let write = EPGSourceWriteModel(ports: .init(
            setEnabled: { _, _, _ in throw EPGSourceActionError.parentalLocked },
            setProviderEnabled: { _, _, _ in },
            reorder: { _, _ in .unchanged },
            syncAll: { _ in }
        ))
        write.formDidAppear(session)
        write.setEnabled(row: row, enabled: false, scope: .form(session))
        await waitUntilIdle(write)
        #expect(write.formNotice(for: session)?.message == .parentalLocked)
        #expect(row.isOn == true, "Kein optimistischer Stand: die Zeile bleibt beim gespeicherten Wert")
    }

    // MARK: - V-06 Altfeld und Anbieter mit Marker-Altfeld

    @Test func appleTVOffersOnlySyncAndDeleteOnALegacyRow() {
        let playlistID = UUID()
        let provider = makeRow(id: playlistID, kind: .provider, playlistID: playlistID, target: .provider(playlist: playlistID))
        let legacy = makeRow(
            id: EPGLegacyAdoption.entryID(forPlaylist: playlistID),
            kind: .legacy, playlistID: playlistID, target: .provider(playlist: playlistID)
        )
        let ownRows = [legacy]

        let legacyActions = EPGSourceTVRules.detailActions(for: legacy, ownRows: ownRows)
        #expect(!legacyActions.canToggle)
        #expect(!legacyActions.canEditInterval)
        #expect(legacyActions.canSync)
        #expect(legacyActions.canDelete)
        #expect(legacyActions.showsChangeOnPhoneHint)
        #expect(!legacyActions.showsReorder)

        let providerActions = EPGSourceTVRules.detailActions(for: provider, ownRows: ownRows)
        #expect(!providerActions.canToggle, "Anbieter mit Marker-Altfeld sperrt den Schalter auf Apple TV (P7-N3)")
        #expect(!providerActions.canEditInterval, "Anbieter mit Marker-Altfeld sperrt das Intervall auf Apple TV (P7-N3)")
        #expect(providerActions.canSync)
        #expect(!providerActions.canDelete)
        #expect(providerActions.showsChangeOnPhoneHint)
        #expect(!providerActions.showsReorder)

        // Gegenprobe: Anbieter ohne Marker-Altfeld darf Schalter und Intervall anbieten.
        let freeProviderActions = EPGSourceTVRules.detailActions(for: provider, ownRows: [])
        #expect(freeProviderActions.canToggle)
        #expect(freeProviderActions.canEditInterval)
        #expect(!freeProviderActions.showsChangeOnPhoneHint)
    }

    @Test func aBlockedAdoptionReportsChangeOnPhone() async {
        #expect(EPGSourceWriteModel.message(for: EPGAdoptionError.blockedOnAppleTV) == .changeOnPhone)

        let row = makeRow(id: UUID(), kind: .legacy, playlistID: UUID())
        let session = EPGFormSession()
        let write = EPGSourceWriteModel(ports: .init(
            setEnabled: { _, _, _ in throw EPGAdoptionError.blockedOnAppleTV },
            setProviderEnabled: { _, _, _ in },
            reorder: { _, _ in .unchanged },
            syncAll: { _ in }
        ))
        write.formDidAppear(session)
        write.setEnabled(row: row, enabled: false, scope: .form(session))
        await waitUntilIdle(write)
        #expect(write.formNotice(for: session)?.message == .changeOnPhone)
    }

    // MARK: - V-08 Nach oben/unten und Rand-Fokus

    @Test func edgeMovesHandFocusToTheOppositeAction() {
        #expect(
            EPGSourceTVRules.reorderFocusAfterMove(attempted: .moveDown, canMoveUp: true, canMoveDown: false) == .moveUp,
            "Am unteren Rand wandert der Fokus auf „Nach oben“"
        )
        #expect(
            EPGSourceTVRules.reorderFocusAfterMove(attempted: .moveUp, canMoveUp: false, canMoveDown: true) == .moveDown,
            "Am oberen Rand wandert der Fokus auf „Nach unten“"
        )
        #expect(
            EPGSourceTVRules.reorderFocusAfterMove(attempted: .moveDown, canMoveUp: true, canMoveDown: true) == .moveDown,
            "In der Mitte bleibt der Fokus auf der gedrückten Richtung"
        )
        #expect(
            EPGSourceTVRules.reorderFocusAfterMove(attempted: .moveUp, canMoveUp: false, canMoveDown: false) == nil
        )
    }

    @Test func legacyRowsOfferNoMoveOnAppleTV() {
        let ownA = makeRow(id: UUID(), kind: .own, position: 1)
        let ownB = makeRow(id: UUID(), kind: .own, position: 2)
        let legacy = makeRow(id: UUID(), kind: .legacy, playlistID: UUID())
        let ownRows = [ownA, ownB, legacy]

        let legacyActions = EPGSourceTVRules.detailActions(for: legacy, ownRows: ownRows)
        #expect(!legacyActions.showsReorder)
        #expect(!legacyActions.canMoveUp, "Altfeld-Zeilen bieten auf Apple TV nie „Nach oben“ an")
        #expect(!legacyActions.canMoveDown)

        let firstOwn = EPGSourceTVRules.detailActions(for: ownA, ownRows: ownRows)
        #expect(firstOwn.showsReorder)
        #expect(firstOwn.position == 1)
        #expect(firstOwn.totalOwnCount == 2)
        #expect(!firstOwn.canMoveUp)
        #expect(firstOwn.canMoveDown)

        let secondOwn = EPGSourceTVRules.detailActions(for: ownB, ownRows: ownRows)
        #expect(secondOwn.showsReorder)
        #expect(secondOwn.position == 2)
        #expect(secondOwn.totalOwnCount == 2)
        #expect(secondOwn.canMoveUp)
        #expect(!secondOwn.canMoveDown, "Altfeld darunter erlaubt kein „Nach unten“ für die letzte eigene Quelle")
    }

    // MARK: - V-09 Fokus nach Löschen

    @Test func afterDeleteFocusGoesToTheNeighbourCard() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(EPGSourceTVRules.neighbourCardID(afterDeleting: a, in: [a, b, c]) == b)
        #expect(EPGSourceTVRules.neighbourCardID(afterDeleting: b, in: [a, b, c]) == c)
        #expect(EPGSourceTVRules.neighbourCardID(afterDeleting: c, in: [a, b, c]) == b)
        #expect(EPGSourceTVRules.neighbourCardID(afterDeleting: a, in: [a]) == nil)
        #expect(EPGSourceTVRules.neighbourCardID(afterDeleting: UUID(), in: [a, b]) == nil)
    }

    // MARK: - V-12 Fortschritt ohne Ansage

    @Test func progressStepsAnnounceNothing() {
        let waiting = EPGSourceRowStatus(phase: .waiting, age: nil)
        let run1 = EPGSourceRowStatus(phase: .running(count: 10), age: nil)
        let run2 = EPGSourceRowStatus(phase: .running(count: 25), age: nil)
        let done = EPGSourceRowStatus(phase: .updated(Date(timeIntervalSince1970: 100)), age: nil)

        #expect(EPGSourceRowStatus.announcement(from: nil, to: waiting) == nil)
        #expect(EPGSourceRowStatus.announcement(from: waiting, to: run1) == .started)
        #expect(EPGSourceRowStatus.announcement(from: run1, to: run2) == nil, "Fortschrittszahlen lösen keine Ansage aus")
        #expect(EPGSourceRowStatus.announcement(from: run2, to: done) == .ended)
    }

    // MARK: - V-13 Rail-Kurzwert

    @Test func theRailChipCountsEffectiveOwnSources() {
        var changes: [EPGSourceChange] = []
        for idx in 0..<6 {
            changes.append(EPGSourceChange(
                entryID: UUID(), kindRaw: EPGChangeKind.create.rawValue, counter: idx,
                createdAt: Date(timeIntervalSince1970: Double(idx + 1)),
                displayName: "Q\(idx)", addressVersionID: UUID(), flag: true, sortIndex: idx
            ))
        }
        let disabledID = UUID()
        changes.append(EPGSourceChange(
            entryID: disabledID, kindRaw: EPGChangeKind.create.rawValue, counter: 10,
            createdAt: Date(timeIntervalSince1970: 20),
            displayName: "Aus", addressVersionID: UUID(), flag: false, sortIndex: 10
        ))
        let state = EPGSourceListState.build(sources: [], changes: changes, metas: [], addresses: nil)
        #expect(EPGSourceTVRules.railChipCount(for: state) == 5, "Höchstens 5 wirksame eigene Quellen")
    }

    // MARK: - Lokales Adress-Signal für ausgeschaltete Quelle & Verwerfung beim Wieder-Sperren

    @Test func localAddressSignalClearsMissingOnDisabledSourceAndDiscardsOnRelock() async {
        let entryID = UUID()
        let versionID = UUID()
        let disabledCreate = EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 10), displayName: "Ausgeschaltet",
            addressVersionID: versionID, flag: false, sortIndex: 0
        )

        let store = SnapshotSequence([
            EPGSourceAddressSnapshot(localVersions: [entryID: []]),
            EPGSourceAddressSnapshot(localVersions: [entryID: [versionID]])
        ])
        let (signals, feed) = AsyncStream.makeStream(of: Void.self)
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { await store.next() },
            addressSignals: { signals }
        ))

        let observing = Task { await model.observeLiveStreams() }
        await model.refreshAddresses()
        let before = EPGSourceListState.build(
            sources: [], changes: [disabledCreate], metas: [], addresses: model.addresses
        )
        #expect(before.ownRows.first?.isOn == false)
        #expect(before.ownRows.first?.address == .missing)
        #expect(before.ownRows.first.flatMap { EPGSourceRowStatus.resolve(row: $0, run: nil)?.phase } == .addressMissing)

        // Lokales Schreiben/Nachzug meldet Erfolg — Zeilenkennungen und Laufstatus bleiben unverändert.
        feed.yield(())
        for _ in 0..<200 where model.addresses?.localVersions[entryID] != [versionID] {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let after = EPGSourceListState.build(
            sources: [], changes: [disabledCreate], metas: [], addresses: model.addresses
        )
        #expect(after.ownRows.first?.address == .local, "„Adresse fehlt“ verschwindet auch bei ausgeschalteter Quelle")
        #expect(after.ownRows.first.flatMap { EPGSourceRowStatus.resolve(row: $0, run: nil) } == nil)

        feed.finish()
        observing.cancel()
        await observing.value

        // Gegenprobe AT-4: Eine wartende Lesung über `stop()` (Wieder-Sperren) hinweg wird verworfen.
        let gate = AsyncGate()
        let relockModel = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: {
                await gate.wait()
                return EPGSourceAddressSnapshot(localVersions: [entryID: [versionID]])
            }
        ))
        relockModel.requestAddressRead()
        #expect(await gate.waitUntilArrived())
        relockModel.stop()
        await gate.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(relockModel.addresses == nil, "Nach dem Wieder-Sperren weist die späte Lesung nichts mehr zu")
    }

    // MARK: - Reihenfolgeunabhängiger Löschfokus (alle Wege)

    @Test func pendingFocusWaitsForDeletionAndHandlesFallbacks() {
        let provider = UUID()
        let a = UUID(), b = UUID(), c = UUID()

        // 1. Rückruf vor `@Query`: `b` steht noch in der Liste → warten, nicht vorzeitig fokussieren.
        let pendingMid = EPGSourceTVRules.PendingFocus.afterDelete(
            deletedID: b, preferredNeighbourID: c, fallbackID: provider
        )
        #expect(EPGSourceTVRules.resolvePendingFocus(pendingMid, currentRowIDs: [provider, a, b, c]) == .wait)

        // 2. `@Query` bestätigt Verschwinden von `b` → Nachbar `c`.
        #expect(EPGSourceTVRules.resolvePendingFocus(pendingMid, currentRowIDs: [provider, a, c]) == .row(c))

        // 3. Gleichzeitig verschwundener Nachbar `c` → Fallback `provider`.
        #expect(EPGSourceTVRules.resolvePendingFocus(pendingMid, currentRowIDs: [provider, a]) == .row(provider))

        // 4. Letzte eigene Karte gelöscht, kein Nachbar, kein Fallback mehr vorhanden → `.syncAll`.
        let pendingLast = EPGSourceTVRules.PendingFocus.afterDelete(
            deletedID: a, preferredNeighbourID: nil, fallbackID: nil
        )
        #expect(EPGSourceTVRules.resolvePendingFocus(pendingLast, currentRowIDs: [a]) == .wait)
        #expect(EPGSourceTVRules.resolvePendingFocus(pendingLast, currentRowIDs: []) == .syncAll)

        // 5. Normale Rückkehr (Menü), auch wenn die Karte inzwischen verschwunden ist.
        #expect(EPGSourceTVRules.resolvePendingFocus(.returnTo(b), currentRowIDs: [provider, a, b]) == .row(b))
        #expect(EPGSourceTVRules.resolvePendingFocus(.returnTo(b), currentRowIDs: [provider, a]) == .row(provider))
        #expect(EPGSourceTVRules.resolvePendingFocus(.returnTo(b), currentRowIDs: []) == .syncAll)
    }

    // MARK: - Bestätigte Umsortierung (Ansage & Randfokus nie vor Bestätigung)

    @Test func confirmedReorderEffectStaysSilentOnRejectionAndAnnouncesConfirmedMove() {
        // Abweisung oder noch unbestätigt: Position unverändert → keine Ansage, kein Fokuswechsel.
        let rejected = EPGSourceTVRules.confirmedReorderEffect(
            attempted: .moveDown,
            previousConfirmedPosition: 2,
            currentConfirmedPosition: 2,
            canMoveUp: true,
            canMoveDown: true
        )
        #expect(rejected.announcedPosition == nil)
        #expect(rejected.nextFocus == nil)

        // Bestätigt am unteren Rand (2 → 3): Ansage 3, Fokus wechselt auf „Nach oben“.
        let bottomEdge = EPGSourceTVRules.confirmedReorderEffect(
            attempted: .moveDown,
            previousConfirmedPosition: 2,
            currentConfirmedPosition: 3,
            canMoveUp: true,
            canMoveDown: false
        )
        #expect(bottomEdge.announcedPosition == 3)
        #expect(bottomEdge.nextFocus == .moveUp)

        // Bestätigt am oberen Rand (2 → 1): Ansage 1, Fokus wechselt auf „Nach unten“.
        let topEdge = EPGSourceTVRules.confirmedReorderEffect(
            attempted: .moveUp,
            previousConfirmedPosition: 2,
            currentConfirmedPosition: 1,
            canMoveUp: false,
            canMoveDown: true
        )
        #expect(topEdge.announcedPosition == 1)
        #expect(topEdge.nextFocus == .moveDown)
    }

    // MARK: - Hilfen

    private func makeRow(
        id: UUID,
        kind: EPGSourceRow.Kind,
        playlistID: UUID? = nil,
        position: Int = 0,
        isOn: Bool = true,
        address: EPGSourceAddressState = .local,
        target: EPGRefreshTarget? = nil
    ) -> EPGSourceRow {
        EPGSourceRow(
            id: id, kind: kind, playlistID: playlistID, name: "Test", position: position,
            isOn: isOn, isEffective: true, address: address, note: nil,
            target: target ?? (kind == .own ? .external(entryID: id) : nil),
            lastRefreshAt: nil, intervalHours: 12, storedFailure: nil
        )
    }

    private func waitUntilIdle(_ write: EPGSourceWriteModel) async {
        for _ in 0..<200 {
            if !write.isBusy { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private extension EPGSourceTVRulesHostedTests {
    // MARK: - PR 8 (§6.3): „Vom iPhone übertragen“ nur bei eigener Quelle mit fehlender Adresse

    @Test func transferButtonAppearsOnlyForOwnSourceWithMissingAddress() {
        let ownMissing = makeRow(id: UUID(), kind: .own, address: .missing)
        let ownLocal = makeRow(id: UUID(), kind: .own, address: .local)
        let ownUnknown = makeRow(id: UUID(), kind: .own, address: .unknown)
        let legacyMissing = makeRow(id: UUID(), kind: .legacy, playlistID: UUID(), address: .missing)
        let providerMissing = makeRow(id: UUID(), kind: .provider, playlistID: UUID(), address: .missing)
        let ownRows = [ownMissing, ownLocal, ownUnknown, legacyMissing]

        #expect(EPGSourceTVRules.detailActions(for: ownMissing, ownRows: ownRows).canTransferFromIPhone)
        #expect(!EPGSourceTVRules.detailActions(for: ownLocal, ownRows: ownRows).canTransferFromIPhone)
        #expect(!EPGSourceTVRules.detailActions(for: ownUnknown, ownRows: ownRows).canTransferFromIPhone)
        #expect(!EPGSourceTVRules.detailActions(for: legacyMissing, ownRows: ownRows).canTransferFromIPhone)
        #expect(!EPGSourceTVRules.detailActions(for: providerMissing, ownRows: ownRows).canTransferFromIPhone)
    }
}

private actor SnapshotSequence {
    private let values: [EPGSourceAddressSnapshot]
    private var index = 0
    init(_ values: [EPGSourceAddressSnapshot]) { self.values = values }
    func next() -> EPGSourceAddressSnapshot {
        let value = values[min(index, values.count - 1)]
        if index + 1 < values.count { index += 1 }
        return value
    }
}

private actor AsyncGate {
    private var arrived = false
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        arrived = true
        if !isOpen {
            await withCheckedContinuation { waiter = $0 }
        }
    }

    func open() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }

    func waitUntilArrived() async -> Bool {
        for _ in 0..<200 {
            if arrived { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}
