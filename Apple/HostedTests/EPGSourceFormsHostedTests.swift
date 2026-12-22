import Foundation
import Security
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// Hält einen Aufruf an, bis der Test ihn freigibt; zählt Ankünfte. Die Wartezeit ist gedeckelt.
actor FormHold {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var arrived = 0

    func pass() async {
        arrived += 1
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    /// Meldet nur die Ankunft; wer so wartet, wartet selbst abbrechbar.
    func arrive() { arrived += 1 }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func waitUntilArrived(_ count: Int) async -> Bool {
        for _ in 0..<400 {
            if arrived >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

actor FormCalls {
    private(set) var names: [String] = []
    func note(_ name: String) { names.append(name) }
}

@MainActor func formWait(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// Macht ein Formular sichtbar (Klasse R): Nur Meldungen und Wirkungen des aktiven Formularvorgangs gelten.
@MainActor func openForm(_ model: EPGSourceWriteModel) -> EPGFormSession {
    let session = EPGFormSession()
    model.formDidAppear(session)
    return session
}

func formOwnRow(_ id: UUID = UUID(), target: Bool = true, interval: Int? = nil) -> EPGSourceRow {
    var row = EPGSourceRow(
        id: id, kind: .own, playlistID: nil, name: "Q", position: 1, isOn: true, isEffective: target, address: .local,
        note: nil, target: target ? .external(entryID: id) : nil, lastRefreshAt: nil, storedFailure: nil
    )
    row.intervalHours = interval
    return row
}

@MainActor func formPorts(
    calls: FormCalls = FormCalls(), hold: FormHold? = nil,
    create: @escaping @Sendable () async throws -> Void = {},
    sync: @escaping @Sendable () async throws -> EPGRunResult? = { nil }
) -> EPGSourceWriteModel.Ports {
    var ports = EPGSourceWriteModel.Ports(
        setEnabled: { _, _, _ in }, setProviderEnabled: { _, _, _ in }, reorder: { _, _ in .changed }, syncAll: { _ in }
    )
    ports.create = { _, _ in await calls.note("create"); await hold?.pass(); try await create(); return UUID() }
    ports.rename = { _, _, _ in await calls.note("rename"); await hold?.pass() }
    ports.setAddress = { _, _, _ in await calls.note("setAddress"); await hold?.pass() }
    ports.setInterval = { _, hours, _ in await calls.note("setInterval\(hours)"); await hold?.pass() }
    ports.delete = { _, _ in await calls.note("delete"); await hold?.pass() }
    ports.sync = { _ in await calls.note("sync"); return try await sync() }
    ports.cancelSync = { _ in await calls.note("cancel") }
    return ports
}

/// B-905 PR 6c, Plan §24.6: die Formular-Logik, der Entwurf der Adresse mit seiner Probe und die Formular-Handlungen des
/// Schreibmodells.
@Suite @MainActor struct EPGSourceFormsHostedTests {
    // MARK: - F-01, F-02, F-03, F-05: Sichern

    @Test func savingClosesTheFormOnlyAfterTheCallReturned() async {
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(hold: hold))
        let form = openForm(model)
        var closed = false

        model.create(name: "Neu", address: "https://neu.example.test/g.xml", session: form) { closed = true }
        #expect(await hold.waitUntilArrived(1))
        #expect(closed == false, "solange der Aufruf läuft, bleibt das Formular offen")
        #expect(model.isBusy)
        await hold.open()

        #expect(await formWait { closed })
        #expect(model.isBusy == false)
    }

    @Test func aSecondSaveDuringASaveIsIgnored() async {
        let hold = FormHold()
        let calls = FormCalls()
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls, hold: hold))
        let form = openForm(model)
        var closings = 0

        model.create(name: "Neu", address: "https://neu.example.test/g.xml", session: form) { closings += 1 }
        #expect(await hold.waitUntilArrived(1))
        model.create(name: "Neu", address: "https://neu.example.test/g.xml", session: form) { closings += 1 }
        model.rename(row: formOwnRow(), name: "X", session: form) { closings += 1 }
        model.delete(row: formOwnRow(), session: form) { closings += 1 }
        await hold.open()

        #expect(await formWait { !model.isBusy })
        #expect(await calls.names == ["create"], "genau ein Auftrag")
        #expect(closings == 1)
    }

    @Test func aCreateBeyondTheLimitKeepsTheForm() async {
        let model = EPGSourceWriteModel(ports: formPorts(create: { throw EPGSourceError.limitReached }))
        let form = openForm(model)
        var closed = false

        model.create(name: "Sechste", address: "https://s.example.test/g.xml", session: form) { closed = true }

        #expect(await formWait { !model.isBusy })
        #expect(closed == false, "das Formular bleibt")
        #expect(model.notice == .init(message: .limitReached, scope: .form(form)))
    }

    @Test func leavingDuringASaveStillCreatesExactlyOneSource() async {
        let hold = FormHold()
        let calls = FormCalls()
        let draft = EPGAddressDraft(ports: .init(probe: { _ in nil }))
        draft.edit("https://neu.example.test/g.xml")
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls, hold: hold))
        let form = openForm(model)
        var closed = false
        let address = draft.text
        model.create(name: "Neu", address: address, session: form) { draft.clear(); closed = true }
        #expect(await hold.waitUntilArrived(1))

        // Zurück während des Sicherns: Die Seite räumt ihren Entwurf; der Auftrag hat die Adresse als Wert.
        draft.clear()
        await hold.open()

        #expect(await formWait { closed })
        #expect(await calls.names == ["create"], "genau ein Auftrag, nicht keiner und nicht zwei")
    }

    @Test func aFailureShowsAFixedMessageInTheFormAndNeverTheErrorText() async {
        struct Secret: Error, CustomStringConvertible { let description = "https://geheim.example/?token=1" }
        let model = EPGSourceWriteModel(ports: formPorts(create: { throw Secret() }))
        let form = openForm(model)

        model.create(name: "X", address: "https://x.example.test/g.xml", session: form) {}

        #expect(await formWait { !model.isBusy })
        #expect(model.notice == .init(message: .saveFailed, scope: .form(form)))
        #expect(!model.notice!.message.string.contains("geheim"))
    }

    // MARK: - F-04, F-11, F-12: Logik und Entwurf

    @Test func invalidAddressesNeverReachTheStore() {
        for address in ["", "  ", "kein url", "ftp://x.example.test/a.xml", "http://", "file:///etc/hosts"] {
            #expect(EPGSourceFormLogic.canSaveNew(address: address, activeCount: 0, isBusy: false) == false)
            #expect(EPGSourceFormLogic.canSaveAddress(address: address, isBusy: false) == false)
        }
        #expect(EPGSourceFormLogic.canSaveNew(address: " https://ok.example.test/a.xml ", activeCount: 4, isBusy: false))
        #expect(EPGSourceFormLogic.canSaveNew(address: "https://ok.example.test/a.xml", activeCount: 5, isBusy: false) == false,
                "bei fünf aktiven gesperrt")
        #expect(EPGSourceFormLogic.canSaveNew(address: "https://ok.example.test/a.xml", activeCount: 0, isBusy: true) == false)
    }

    @Test func theDefaultNameNeverDerivesFromTheAddress() {
        let empty = EPGSourceFormLogic.newSourceName(entered: "  ", position: 3)
        #expect(empty == String(localized: "Eigene Quelle \(3.formatted())"))
        #expect(EPGSourceFormLogic.newSourceName(entered: " Meine ", position: 3) == "Meine")
        #expect(!empty.contains("example"))
    }

    @Test func anUntouchedNameFollowsTheRemoteChange() {
        #expect(EPGSourceFormLogic.shownName(edited: nil, stored: "Alt") == "Alt")
        #expect(EPGSourceFormLogic.shownName(edited: nil, stored: "Anderswo geändert") == "Anderswo geändert")
        #expect(EPGSourceFormLogic.nameToSave(edited: nil, stored: "Alt") == nil, "nichts bearbeitet: nichts zu sichern")
    }

    @Test func aDirtyNameSurvivesAndOnlyTheNameIsWritten() async {
        let calls = FormCalls()
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls))
        let form = openForm(model)
        let draft = EPGSourceDetailDraft()
        draft.editName("  Mein Name ")

        // Der Name wurde anderswo geändert: Die Eingabe bleibt stehen.
        #expect(EPGSourceFormLogic.shownName(edited: draft.editedName, stored: "Anderswo") == "  Mein Name ")
        let toSave = EPGSourceFormLogic.nameToSave(edited: draft.editedName, stored: "Anderswo")
        #expect(toSave == "Mein Name")

        model.rename(row: formOwnRow(), name: toSave!, session: form) { draft.nameSaved(submitted: toSave!) }
        #expect(await formWait { !model.isBusy })
        #expect(await calls.names == ["rename"], "nur der Name, kein Intervall, keine Adresse")
        #expect(draft.editedName == nil, "danach folgt das Feld wieder dem Stand")
        #expect(EPGSourceFormLogic.nameToSave(edited: "Alt", stored: "Alt") == nil, "unverändert: kein Sichern")
        #expect(EPGSourceFormLogic.nameToSave(edited: "   ", stored: "Alt") == nil, "leer: kein Sichern")
    }

    // MARK: - F-13, F-15, F-16, F-17, F-21

    @Test func aRemoteDeleteClosesTheOpenForms() {
        typealias Logic = EPGSourceFormLogic
        #expect(Logic.closure(isGone: true, hasSeenRow: true, deletedHere: false) == .closeAndReport, "anderswo gelöscht")
        #expect(Logic.closure(isGone: true, hasSeenRow: true, deletedHere: true) == .close, "selbst gelöscht: kein Hinweis")
        #expect(Logic.closure(isGone: true, hasSeenRow: false, deletedHere: false) == .stay, "nie gesehen: nichts schließen")
        #expect(Logic.closure(isGone: false, hasSeenRow: true, deletedHere: false) == .stay)

        let model = EPGSourceWriteModel(ports: formPorts())
        model.reportDeletedElsewhere(kind: .own)
        #expect(model.notice == .init(message: .deletedElsewhere, scope: .ownSources))
        model.reportDeletedElsewhere(kind: .provider)
        #expect(model.notice == .init(message: .deletedElsewhere, scope: .playlists))
    }

    @Test func theIntervalPickerShowsTheStoredValue() async {
        #expect(EPGSourceFormLogic.shownInterval(of: formOwnRow(interval: nil)) == 12, "ohne Zeile die Vorgabe")
        for hours in [0, 6, 12, 24, 48] {
            #expect(EPGSourceFormLogic.shownInterval(of: formOwnRow(interval: hours)) == hours)
        }
        let calls = FormCalls()
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls))
        let form = openForm(model)
        model.setInterval(row: formOwnRow(), hours: 24, session: form)
        #expect(await formWait { !model.isBusy })
        #expect(await calls.names == ["setInterval24"], "sofort ein Auftrag")
    }

    @Test func syncAndCancelLeaveNoErrorState() async {
        let calls = FormCalls()
        let id = UUID()
        let own = formOwnRow(id)
        let provider = EPGSourceRow(
            id: UUID(), kind: .provider, playlistID: UUID(), name: "P", position: 0, isOn: true, isEffective: true,
            address: .local, note: nil, target: .provider(playlist: UUID()), lastRefreshAt: nil, storedFailure: nil
        )
        // Abbruch (nil), ein Fehlerwort und ein Anbieter-Fehler setzen nichts — der Stand kommt vom Brett.
        for result in [nil, EPGRunResult.failed(.download), EPGRunResult.updated(count: 1, truncated: false), .superseded] {
            let model = EPGSourceWriteModel(ports: formPorts(calls: calls, sync: { result }))
            let form = openForm(model)
            model.sync(row: own, session: form)
            try? await Task.sleep(for: .milliseconds(30))
            #expect(model.notice == nil, "\(String(describing: result)) setzt keinen Zustand")
            #expect(model.isBusy == false, "kein Schreibauftrag, kein eigener läuft-Zustand")
        }
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls, sync: { .failed(nil) }))
        let form = openForm(model)
        model.sync(row: provider, session: form)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.notice == nil, "ein Anbieter-Fehler steht im Brett, nicht als Meldung")
        model.sync(row: own, session: form)
        #expect(await formWait { model.notice != nil })
        #expect(model.notice == .init(message: .syncFailed, scope: .form(form)), "nur Meldung, vor dem ersten Bretteintrag")
        model.cancelSync(row: own)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await calls.names.contains("cancel"))
    }

    @Test func anIneffectiveSourceOffersNoSync() async {
        let calls = FormCalls()
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls))
        let form = openForm(model)

        model.sync(row: formOwnRow(target: false), session: form)
        model.cancelSync(row: formOwnRow(target: false))
        try? await Task.sleep(for: .milliseconds(30))

        #expect(await calls.names.isEmpty, "ohne Ziel kein Abruf")
    }

    @Test func closedGateOffersNoFormAndNoProbe() async {
        // Ohne Anschluss (vor dem Anbringen, geschlossener Schalter) lehnt jede Formular-Handlung ab, und nichts schließt.
        let model = EPGSourceWriteModel()
        let form = openForm(model)
        var closed = false
        model.create(name: "X", address: "https://x.example.test/g.xml", session: form) { closed = true }
        #expect(await formWait { !model.isBusy })
        #expect(closed == false)
        #expect(model.notice == .init(message: .saveFailed, scope: .form(form)))
        let row = formOwnRow()
        for action in [
            { model.rename(row: row, name: "X", session: form) { closed = true } },
            { model.setAddress(row: row, address: "https://x.example.test/g.xml", session: form) { closed = true } },
            { model.delete(row: row, session: form) { closed = true } }
        ] {
            action()
            #expect(await formWait { !model.isBusy })
        }
        #expect(closed == false)
        // Bei geschlossenem Rückweg (epgSourcesOffered: false) gibt es die Seite „TV-Programm“ nicht.
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild == true)
        #expect(!SettingsPage.pages(in: .content, epgSourcesOffered: false).contains(.tvProgramme))
    }

    @Test func addressDisclosureIsVerbatimInBothLanguages() throws {
        // Der freigegebene Satz E10 (Plan §23.15), wörtlich — nicht umformulieren.
        let german = """
            Die App ruft diese Adresse regelmäßig direkt ab. Der Betreiber der Adresse sieht dabei Ihre IP-Adresse und die \
            Abrufzeiten. Die Adresse wird im Apple-Schlüsselbund gespeichert.
            """
        let english = """
            The app fetches this address directly and regularly. Its operator can see your IP address and the times of \
            access. The address is stored in the Apple keychain.
            """
        for (language, expected) in [("de", german), ("en", english)] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            #expect(bundle.localizedString(forKey: german, value: nil, table: nil) == expected, "\(language)")
        }
    }

    /// Die produktive Verbindung (nicht ihre Nachbildung): Liste und Schreibmodell teilen **eine** Fassade je Container, und
    /// sie erreicht den Koordinator — gleich, wer sie zuerst holt.
    @Test func bothPagesShareOneFacadeThatReachesTheCoordinator() async throws {
        func sentinel(_ container: ModelContainer) -> EPGSourceActions {
            EPGSourceActions(
                sources: EPGSourceRepository(modelContainer: container, addressStore: EPGAddressStore.live()),
                credentials: SourceCredentialStore.live(), isOffered: { true }
            )
        }
        // Zuerst das Lesemodell der Liste.
        let first = try ModelContainerFactory.makeInMemoryContainer()
        let reading = EPGSourcesModel.Ports.live(container: first)
        _ = try? await reading.readAddresses()
        let afterReading = EPGSourceActions.shared(container: first, make: sentinel(first))
        #expect(afterReading.makeCoordinator != nil, "die Fassade, die das Lesemodell erzeugte, kennt den Koordinator")
        // Zuerst das Schreibmodell.
        let second = try ModelContainerFactory.makeInMemoryContainer()
        _ = EPGSourceWriteModel.Ports.live(container: second, proceed: { true })
        let afterWriting = EPGSourceActions.shared(container: second, make: sentinel(second))
        #expect(afterWriting.makeCoordinator != nil)
    }

    @Test func theListRestartsAfterADetailPush() async {
        // Das Verlassen der Liste (Push der Details) ruft `stop()`; die Rückkehr startet Lesung und Status neu.
        let (signals, feed) = AsyncStream.makeStream(of: [EPGRefreshTarget: EPGRunStatus].self)
        let reads = FormCalls()
        let target = EPGRefreshTarget.external(entryID: UUID())
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { signals },
            readStatus: { [target: EPGRunStatus(runID: UUID(), target: target, phase: .waiting)] },
            readAddresses: { await reads.note("read"); return EPGSourceAddressSnapshot() }
        ))
        model.requestAddressRead()
        #expect(await formWait { model.addresses != nil })

        model.stop()
        model.requestAddressRead()
        let observing = Task { await model.observeStatus() }
        feed.yield([:])

        #expect(await formWait { model.statuses[target] != nil }, "der Status wird nach dem Stopp wieder gelesen")
        #expect(await reads.names.count == 2, "und die Adresse wird nach dem Stopp wieder gelesen")
        observing.cancel()
        feed.finish()
    }
}

/// B-905 PR 6c, Plan §24.6 F-06, F-07, F-10, F-20: die Probe und die Entwurfsadresse.
@Suite @MainActor struct EPGAddressDraftHostedTests {
    // MARK: - F-06, F-07, F-10, F-20: Probe und Entwurfsadresse

    @Test func aProbeResultForAnEditedAddressIsDropped() async {
        let hold = FormHold()
        let draft = EPGAddressDraft(ports: .init(probe: { _ in await hold.pass(); return .reachable }))
        draft.edit("https://a.example.test/x.xml")
        draft.startProbe()
        #expect(await hold.waitUntilArrived(1))
        #expect(draft.probeState == .running)

        draft.edit("https://b.example.test/x.xml")
        #expect(draft.probeState == .idle, "die Änderung macht die Probe ungültig")
        await hold.open()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(draft.probeState == .idle, "das späte Ergebnis wird verworfen")
    }

    @Test func aProbeFromAnEarlierRunNeverOverwritesALaterOne() async {
        let first = FormHold()
        let calls = FormCalls()
        let draft = EPGAddressDraft(ports: .init(probe: { text in
            await calls.note(text)
            if text.contains("erste") { await first.pass(); return .reachable }
            return .unreachable
        }))
        draft.edit("https://erste.example.test/x.xml")
        draft.startProbe()
        #expect(await first.waitUntilArrived(1))
        draft.edit("https://zweite.example.test/x.xml")
        draft.startProbe()
        #expect(await formWait { draft.probeState == .done(.unreachable) })
        await first.open()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(draft.probeState == .done(.unreachable), "die ältere Probe überschreibt die neuere nie")
    }

    @Test func aCancelledProbeStatesNothing() async {
        let draft = EPGAddressDraft(ports: .init(probe: { _ in nil }))
        draft.edit("https://a.example.test/x.xml")

        draft.startProbe()

        #expect(await formWait { draft.probeState == .idle })
        try? await Task.sleep(for: .milliseconds(30))
        #expect(draft.probeState == .idle, "ein Abbruch ist kein Befund")
    }

    @Test func stoppingTheFormEndsARunningProbeWithoutAVerdict() async {
        let hold = FormHold()
        let draft = EPGAddressDraft(ports: .init(probe: { _ in await hold.pass(); return .reachable }))
        draft.edit("https://a.example.test/x.xml")
        draft.startProbe()
        #expect(await hold.waitUntilArrived(1))

        draft.stopProbe()
        await hold.open()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(draft.probeState == .idle)
    }

    @Test func aProbeStartedTwiceRunsOnce() async {
        let hold = FormHold()
        let calls = FormCalls()
        let draft = EPGAddressDraft(ports: .init(probe: { _ in await calls.note("probe"); await hold.pass(); return .reachable }))
        draft.edit("https://a.example.test/x.xml")

        draft.startProbe()
        #expect(await hold.waitUntilArrived(1))
        draft.startProbe()
        await hold.open()

        #expect(await formWait { draft.probeState == .done(.reachable) })
        #expect(await calls.names == ["probe"])
    }

    @Test func savingNeverWaitsForAProbe() async {
        let probe = FormHold()
        let draft = EPGAddressDraft(ports: .init(probe: { _ in await probe.pass(); return .reachable }))
        draft.edit("https://a.example.test/x.xml")
        draft.startProbe()
        #expect(await probe.waitUntilArrived(1))
        let model = EPGSourceWriteModel(ports: formPorts())
        let form = openForm(model)
        var closed = false

        #expect(EPGSourceFormLogic.canSaveNew(address: draft.text, activeCount: 0, isBusy: model.isBusy), "die Probe sperrt nie")
        model.create(name: "A", address: draft.text, session: form) { closed = true }

        #expect(await formWait { closed }, "gesichert, obwohl die Probe noch läuft")
        #expect(draft.probeState == .running)
        await probe.open()
    }

    @Test func theDraftAddressNeverOutlivesTheForm() {
        let draft = EPGAddressDraft(ports: .init(probe: { _ in .reachable }))
        draft.edit("https://geheim.example.test/x.xml?token=1")
        draft.startProbe()

        draft.clear()

        #expect(draft.text.isEmpty)
        #expect(draft.probeState == .idle)
    }

    @Test func noNewFileLogsAnAddress() throws {
        // Die neuen Dateien dieses PRs (Quelltext neben diesem Test) enthalten keinen Protokoll- oder Druckaufruf.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = [
            "Shared/EPGSourceFormLogic.swift", "iOS/EPGSourceAddScreen.swift", "iOS/EPGSourceDetailScreen.swift",
            "Shared/EPGSourceWriteModel.swift"
        ]
        let forbidden = ["Log.", "print(", "debugPrint(", "NSLog(", "os_log", "Logger(", "dump(", "OSLog"]
        for file in files {
            let url = root.appendingPathComponent(file)
            let text = try String(contentsOf: url, encoding: .utf8)
            for token in forbidden { #expect(!text.contains(token), "\(file) enthält \(token)") }
        }
    }
}

/// B-905 PR 6c, Plan §24.6 F-18: **am echten Schlüsselbund** — Löschen bricht den Lauf ab, schreibt die Löschzeile und räumt die
/// Fassungen; kein Konto der Quelle bleibt, fremde bleiben.
@Suite(.serialized) struct EPGSourceDeleteKeychainHostedTests {
    private func cleanUp(_ service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ] as CFDictionary)
    }

    @Test @MainActor func deleteCancelsTheRunAndLeavesNoVersion() async throws {
        let service = "de.lokalwerk.iptv.tests.b905.\(UUID().uuidString)"
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: false))
        let repository = EPGSourceRepository(modelContainer: container, addressStore: store)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        cache.setEPGAddressStoreForTesting(store)
        let hold = FormHold()
        let coordinator = EPGRefreshCoordinator(
            container: container,
            dependencies: EPGRefreshDependencies(
                cache: cache, refreshProvider: { _, _ in .refreshed(programmeCount: 1) },
                loadAddress: { try await repository.address(entryID: $0) },
                download: { _, _, _ in
                    // Abbrechbar warten, gedeckelt: Der Lauf endet nur, wenn er abgebrochen wird (sonst nach 30 s).
                    await hold.arrive()
                    for _ in 0..<6_000 {
                        try Task.checkCancellation()
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    throw CancellationError()
                }
            )
        )
        let actions = EPGSourceActions(
            sources: repository, credentials: KeychainCredentialStore(), isAppleTV: false, isOffered: { true },
            coordinator: { coordinator }
        )
        let doomed = try await repository.create(name: "Weg", address: "https://weg.example.test/g.xml")
        let kept = try await repository.create(name: "Bleibt", address: "https://bleibt.example.test/g.xml")
        let target = EPGRefreshTarget.external(entryID: doomed)
        let run = Task { try await actions.syncNow(target, proceed: { true }) }
        #expect(await hold.waitUntilArrived(1))
        #expect(try store.versions(entryID: doomed).count == 1)

        try await actions.delete(entryID: doomed, legacyPlaylist: nil, adoptionName: "", proceed: { true })

        // Der Lauf endete, weil er abgebrochen wurde (nicht erst nach der Frist).
        let started = ContinuousClock.now
        _ = try await run.value
        #expect(ContinuousClock.now - started < .seconds(10), "abgebrochen, nicht abgewartet")
        #expect(try await repository.settings().entry(doomed)?.isDeleted == true)
        #expect(try store.versions(entryID: doomed).isEmpty, "kein Konto der gelöschten Quelle bleibt")
        #expect(try store.versions(entryID: kept).count == 1, "fremde Konten bleiben")
        #expect(try KeychainScopedDeletion.accounts(service: service).count == 1)
    }
}
