import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// **Die Icon-Merker unter der Veröffentlichungsepoche** (B-905 PR 5d, Plan §23.6, §23.11): V-16, V-17 (Speicherseite),
/// V-02. „Ereignis gesendet“ ist hier das Hochzählen des Epochenzählers; zugestellt (`invalidate`) wird nichts —
/// genau das Fenster, das die Epoche absichern soll. Warteschleifen haben einen Zeitdeckel.
@MainActor
@Suite struct ChannelLogoIconEpochTests {
    private final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 40
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    private func makeFixture(epoch: EpochBox?) -> IconFixture {
        let fixture = IconFixture()
        if let epoch { fixture.store.setPublicationEpoch { epoch.current } }
        return fixture
    }

    private func versioned(
        _ fixture: IconFixture, _ address: String?, readNumber: UInt64 = 1, version: EPGReadVersion?
    ) -> EPGIconAnswer {
        EPGIconAnswer(
            outcome: address.map { EPGIconAnswer.Outcome.address($0) } ?? EPGIconAnswer.Outcome.none,
            generation: fixture.generation, readNumber: readNumber, version: version
        )
    }

    private static let versionA = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])
    private static let versionB = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    // MARK: Schreibstellen (positiv und negativ)

    @Test func anAnswerThatCrossedAnEventIsNeverWrittenPositiveOrNegative() {
        let epoch = EpochBox()
        let fixture = makeFixture(epoch: epoch)
        let asked = fixture.store.iconEpoch
        epoch.bump() // Ereignis gesendet, noch nicht zugestellt
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: asked)
        #expect(fixture.store.iconEntries[fixture.key] == nil, "positiver Treffer über das Ereignis hinweg")
        fixture.store.ingest(fixture.answer(nil), for: fixture.key, askedEpoch: asked)
        #expect(fixture.store.iconEntries[fixture.key] == nil, "bestätigtes „kein Icon“ über das Ereignis hinweg")
    }

    @Test func aStoredEntryOfAnOlderPublicationEpochIsNotReadEither() {
        let epoch = EpochBox()
        let fixture = makeFixture(epoch: epoch)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: fixture.store.iconEpoch)
        #expect(fixture.store.currentEntry(for: fixture.key)?.address == fixture.iconURL)

        epoch.bump() // vor der Zustellung lesen
        #expect(fixture.store.currentEntry(for: fixture.key) == nil)
        // Ohne Anbieter heißt das „noch nicht entschieden“, nie „kein Logo“.
        if case .pending = fixture.store.decideLocally(fixture.request(useProvider: false)) {} else {
            Issue.record("ein alter Eintrag darf weder ein Icon noch den Ersatz entscheiden")
        }
    }

    @Test func aChoiceBoundToAnOldEntryIsNotValidAfterTheEvent() throws {
        let epoch = EpochBox()
        let fixture = makeFixture(epoch: epoch)
        let asked = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: asked)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.providerStays, for: choiceKey, epoch: asked, entryVersion: version)
        #expect(fixture.store.validChoice(for: choiceKey) != nil)
        epoch.bump()
        #expect(fixture.store.validChoice(for: choiceKey) == nil)
        // Auch eine Wahl, die noch unter der alten Epoche entschieden wurde, wird nicht mehr geschrieben.
        fixture.store.remember(.providerStays, for: choiceKey, epoch: asked, entryVersion: version)
        #expect(fixture.store.iconChoices[choiceKey]?.entryVersion == version, "die alte Wahl bleibt unverändert")
    }

    /// Durchlauf: Die Antwort trifft zwischen Senden und Zustellung des Ereignisses ein; sie wird verworfen, der
    /// zweite Durchgang fragt neu — und der Eintrag trägt die neue Epoche.
    @Test func anAnswerArrivingBetweenPostAndDeliveryIsDiscardedAndAskedAgain() async throws {
        let epoch = EpochBox()
        let fixture = makeFixture(epoch: epoch)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        fixture.reader.holds = true

        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request(useProvider: false))) }
        #expect(await waitUntil { fixture.reader.waiting == 1 })
        epoch.bump() // Ereignis gesendet; die Zustellung (`invalidate`) bleibt aus
        fixture.reader.release()
        let shape = await task.value

        #expect(fixture.reader.calls == 2, "die überquerte Antwort wurde verworfen und neu erfragt")
        #expect(shape.isIcon)
        #expect(fixture.store.currentEntry(for: fixture.key)?.published == epoch.current)
    }

    /// Reset und Containerwechsel: Der Leserwechsel räumt alles und hebt die lokale Epoche; eine Antwort von vorher
    /// schreibt nichts (gleiche Schreibstelle wie jedes andere Ereignis).
    @Test func aReaderChangeAfterResetDropsEveryEntryAndAnOldAnswer() {
        let epoch = EpochBox()
        let fixture = makeFixture(epoch: epoch)
        let asked = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: asked)
        fixture.store.setIconReader(fixture.reader.reader) // neuer Container
        #expect(fixture.store.iconEntries.isEmpty)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: asked)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
    }

    // MARK: W1 (Fassung)

    @Test func w1ADifferentVersionWithTheSameGenerationForgetsTheSource() {
        let fixture = makeFixture(epoch: nil)
        let other = EPGIconKey(sourceID: fixture.source, channelID: "zweiter-\(UUID())", channelNames: [])
        let third = EPGIconKey(sourceID: fixture.source, channelID: "dritter-\(UUID())", channelNames: [])
        let asked = fixture.store.iconEpoch
        fixture.store.ingest(versioned(fixture, "https://epg.example/1.png", version: Self.versionA), for: fixture.key, askedEpoch: asked)
        fixture.store.ingest(versioned(fixture, nil, version: Self.versionA), for: other, askedEpoch: asked)
        #expect(fixture.store.iconEntries.count == 2)

        // Dieselbe Generation, eine andere Fassung (Reihenfolge der Bestände geändert): die Quelle wird zuerst geräumt.
        fixture.store.ingest(
            versioned(fixture, "https://epg.example/3.png", readNumber: 2, version: Self.versionB), for: third, askedEpoch: asked
        )
        #expect(fixture.store.iconEntries[fixture.key] == nil)
        #expect(fixture.store.iconEntries[other] == nil)
        #expect(fixture.store.iconEntries[third] != nil)
    }

    @Test func theSameVersionKeepsTheOtherEntries() {
        let fixture = makeFixture(epoch: nil)
        let other = EPGIconKey(sourceID: fixture.source, channelID: "zweiter-\(UUID())", channelNames: [])
        let asked = fixture.store.iconEpoch
        fixture.store.ingest(versioned(fixture, "https://epg.example/1.png", version: Self.versionA), for: fixture.key, askedEpoch: asked)
        fixture.store.ingest(versioned(fixture, nil, readNumber: 2, version: Self.versionA), for: other, askedEpoch: asked)
        #expect(fixture.store.iconEntries.count == 2)
    }

    // MARK: Geschlossen (V-02)

    @Test func closedGateIconStoreHasNoPublicationEpoch() {
        let fixture = makeFixture(epoch: nil)
        #expect(fixture.store.iconEpoch.published == 0)
        let asked = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: asked)
        #expect(fixture.store.currentEntry(for: fixture.key)?.address == fixture.iconURL)
        // Ohne Epochenquelle gibt es keine Veröffentlichungsepoche, die einen Eintrag entwerten könnte.
        #expect(fixture.store.iconEpoch == asked)
    }

    // MARK: Nachweis bis zur Zuweisung (Z I3, I4)

    /// Die Schreibungen der Ansicht in Kurzform; Bilder sind nicht vergleichbar.
    private final class Writes {
        var kinds: [String] = []
        func record(_ write: ChannelLogoStore.DisplayWrite) {
            switch write {
            case let .show(_, origin): kinds.append(origin == .icon ? "show-icon" : "show-provider")
            case .upgrade: kinds.append("upgrade")
            case .fail: kinds.append("fail")
            }
        }
    }

    private func runDisplay(_ fixture: IconFixture, request: ChannelLogoStore.LogoRequest) async -> Writes {
        let writes = Writes()
        let runs = ChannelLogoRuns()
        await fixture.store.runDisplay(request, runs: runs, run: runs.begin()) { writes.record($0) }
        return writes
    }

    private func enforcedFixture(_ epoch: EpochBox) -> IconFixture {
        let fixture = IconFixture()
        fixture.store.setPublicationEpoch({ epoch.current }, enforced: true)
        return fixture
    }

    /// T-I1: Die Entscheidung trägt die Epoche, unter der sie fiel; auf dem Altweg (ohne Icon) gibt es keinen Nachweis.
    @Test func aResolutionCarriesTheEpochItWasDecidedUnder() async throws {
        let epoch = EpochBox()
        let fixture = enforcedFixture(epoch)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let proved = await fixture.store.resolveProved(fixture.request(useProvider: false))
        #expect(proved.proof?.epoch.published == epoch.current)
        #expect(fixture.store.admits(proved.proof))
        let legacy = await fixture.store.resolveProved(ChannelLogoStore.LogoRequest(
            url: fixture.providerURL, epgIcon: nil, slot: fixture.slot, displayScale: 3
        ))
        #expect(legacy.proof == nil)
        #expect(fixture.store.admits(nil))
    }

    /// T-I2: Eine Veröffentlichung nach der Entscheidung im Store, vor der Zuweisung, verwirft das Ergebnis; neu entschieden.
    @Test func aPublicationAfterTheStoreDecisionRejectsTheProof() async throws {
        let epoch = EpochBox()
        let fixture = enforcedFixture(epoch)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        var hooks = 0
        fixture.store.beforeDisplayCommitForTesting = {
            hooks += 1
            if hooks == 1 { epoch.bump() }
        }
        let writes = await runDisplay(fixture, request: fixture.request(useProvider: false))
        #expect(writes.kinds == ["show-icon"], "genau eine Schreibung, aus der neuen Entscheidung")
        #expect(hooks == 2)
        #expect(fixture.reader.calls == 2, "die zweite Entscheidung fragte den Leser unter der neuen Epoche")
    }

    /// T-I3: Auch eine zugestellte Invalidierung nach der Entscheidung verwirft das Ergebnis — offen; geschlossen wie bisher nicht.
    @Test func anInvalidationAfterTheStoreDecisionRejectsTheProof() async throws {
        for enforced in [true, false] {
            let epoch = EpochBox()
            let fixture = IconFixture()
            fixture.store.setPublicationEpoch({ epoch.current }, enforced: enforced)
            await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
            fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
            var hooks = 0
            let store = fixture.store
            let source = fixture.source
            store.beforeDisplayCommitForTesting = {
                hooks += 1
                if hooks == 1 { store.invalidate(sourceID: source) }
            }
            let writes = await runDisplay(fixture, request: fixture.request(useProvider: false))
            #expect(writes.kinds == ["show-icon"])
            #expect(fixture.reader.calls == (enforced ? 2 : 1), enforced ? "offen neu entschieden" : "geschlossen wie auf der Basis")
        }
    }

    /// T-I4: Ein Aufwärtswechsel wird nach einer Veröffentlichung nicht mehr geschrieben.
    @Test func anUpgradeIsRejectedAfterAPublication() async throws {
        let epoch = EpochBox()
        let fixture = enforcedFixture(epoch)
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        var hooks = 0
        fixture.store.beforeDisplayCommitForTesting = {
            hooks += 1
            if hooks == 2 { epoch.bump() } // nach dem Aufwärtswechsel im Store, vor der Zuweisung
        }
        let writes = await runDisplay(fixture, request: fixture.request())
        #expect(writes.kinds == ["show-provider"], "das Anbieterlogo steht, der Wechsel wird nicht geschrieben")
    }

    /// T-I5: Bleibt der Nachweis jedes Mal veraltet, gilt nach zwei Neuentscheidungen der Anbieterweg allein; Icons werden nie geschrieben.
    @Test func aRejectedProofLeavesStateAndDisplayUntouched() async throws {
        let epoch = EpochBox()
        let fixture = enforcedFixture(epoch)
        await fixture.providerNet.set(fixture.providerURL, IconFixture.largeLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        var hooks = 0
        fixture.store.beforeDisplayCommitForTesting = {
            hooks += 1
            epoch.bump() // jede Entscheidung wird überholt
        }
        let writes = await runDisplay(fixture, request: fixture.request())
        #expect(writes.kinds == ["show-provider"])
        #expect(hooks == 4, "drei Icon-Entscheidungen und der Anbieterweg")
    }

    /// Z I6a: Ein Fassungswechsel der Quelle zwischen Entscheidung und Anzeige — bei unveränderten Epochen —
    /// macht den Nachweis ungültig. Erstzuweisung und Aufwärtswechsel getrennt.
    @Test(arguments: [false, true])
    func aVersionChangeBetweenDecisionAndDisplayRejectsTheProof(upgrade: Bool) async throws {
        let epoch = EpochBox()
        let fixture = enforcedFixture(epoch)
        let address = fixture.iconURL.absoluteString
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        if upgrade { await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo) }
        fixture.reader.answers[fixture.key] = versioned(fixture, address, readNumber: 1, version: Self.versionA)
        let other = EPGIconKey(sourceID: fixture.source, channelID: "zweiter-\(UUID())", channelNames: [])
        var hooks = 0
        let store = fixture.store
        let swapAt = upgrade ? 2 : 1 // vor der Zuweisung beziehungsweise nach dem Aufwärtswechsel im Store
        store.beforeDisplayCommitForTesting = {
            hooks += 1
            guard hooks == swapAt else { return }
            // Eine jüngere Leserantwort mit anderer Fassung derselben Quelle räumt die Merker — ohne eine Epoche zu ändern.
            fixture.reader.answers[fixture.key] = self.versioned(fixture, address, readNumber: 3, version: Self.versionB)
            store.ingest(
                self.versioned(fixture, nil, readNumber: 2, version: Self.versionB), for: other, askedEpoch: store.iconEpoch
            )
        }
        let epochBefore = store.iconEpoch
        let writes = await runDisplay(fixture, request: upgrade ? fixture.request() : fixture.request(useProvider: false))
        #expect(store.iconEpoch == epochBefore, "keine Epoche hat sich geändert")
        if upgrade {
            #expect(writes.kinds == ["show-provider"], "der Wechsel aus der alten Fassung wird nicht geschrieben")
        } else {
            #expect(writes.kinds == ["show-icon"], "genau eine Schreibung, aus der neuen Entscheidung")
            #expect(fixture.reader.calls == 2, "die zweite Entscheidung fragte den Leser unter der neuen Fassung")
        }
    }
}
