import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
import IPTVPairing
@testable import IPTVPlayer_iOS

/// B-765 (Vertrauensgrenze, Kopplungs-Empfang): `CredentialPairingStore` ist ein `internal` App-
/// Layer-Typ (`Apple/Shared/CredentialPairingStore.swift`) — kein Paket-Testziel kann ihn direkt
/// erreichen. Hosted statt Paket, weil `CredentialPairingStore.init` einen `ModelContainer` baut
/// (`SourceRepository.make`); die eigentliche Prüfung selbst braucht keine echte Keychain (ein
/// Prozessspeicher-Fake reicht), sitzt aber trotzdem hier, weil der Typ nur app-gehostet
/// erreichbar ist.
///
/// Deckt den dritten Vertragspunkt ab: eine Adresse, die NICHT durchs Formular (`SourceFormLogic.
/// isFormValid`) lief, muss vor `updateSecret` an derselben Kern-Regel scheitern
/// (`M3UEPGAddressResolution.validHTTPURL`) wie Formular und Import — der Report zählt die Quelle
/// als nicht geschrieben (`.storeFailed`), OHNE zu werfen (Muster „gezählt statt verschluckt").
@MainActor
@Suite struct PairingAddressValidationHostedTests {
    private struct Passcode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    /// Ein Build ohne Jugendschutz hat jedes Tor offen.
    private func openModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: Passcode(), isOffered: false)
    }

    /// PIN gesetzt, Sitzung gesperrt: kein Tor ist offen.
    private func lockedModel() async -> ParentalControlModel {
        let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: Passcode(), isOffered: true)
        await model.load()
        if let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        model.appEnteredBackground()
        return model
    }

    /// Legt die Quellenzeile an, auf die der Empfang schreibt (Plan 9b: ohne Zeile gibt es kein Secret).
    private func seedSource(_ container: ModelContainer, credentialRef: UUID) async throws -> UUID {
        try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Quelle", credentialRef: credentialRef)
    }

    /// Test-Fake für `CredentialStoring` — Prozessspeicher statt echter Keychain, analog zum
    /// paketseitigen `InMemoryCredentialStore` (hier nicht wiederverwendbar: das dortige `@testable
    /// import IPTVSync` ist auf das Paket-Testziel beschränkt).
    private final class FakeCredentialStore: CredentialStoring, @unchecked Sendable {
        private var storage: [UUID: Data] = [:]
        func save(credentialRef: UUID, secret: Data) throws { storage[credentialRef] = secret }
        func load(credentialRef: UUID) throws -> Data {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
        func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
        func value(for credentialRef: UUID) -> Data? { storage[credentialRef] }
    }

    @Test("Ein M3U-Secret mit file://-Adresse zählt als nicht geschrieben, wirft aber nicht")
    func rejectsFileSchemeM3USecretWithoutThrowing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let credentialRef = UUID()
        let sourceID = try await seedSource(container, credentialRef: credentialRef)
        let payload = PairingPayload(secretsBySourceID: [sourceID: Data("file:///etc/passwd".utf8)])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: credentialRef)]

        let report = await store.store(payload: payload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .storeFailed)
        #expect(report.storedCount == 0)
        #expect(report.storeFailedCount == 1)
        #expect(keychain.value(for: credentialRef) == nil) // nie geschrieben, nicht nur als Fehler gemeldet.
    }

    @Test("Ein Xtream-Secret mit leerem Host zählt als nicht geschrieben")
    func rejectsEmptyHostXtreamSecretWithoutThrowing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let credentialRef = UUID()
        let sourceID = try await seedSource(container, credentialRef: credentialRef)
        let payload = try XtreamCredentialPayload(host: "", port: 8080, username: "demo", password: "secret", https: false).encoded()
        let pairingPayload = PairingPayload(secretsBySourceID: [sourceID: payload])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: credentialRef)]

        let report = await store.store(payload: pairingPayload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .storeFailed)
        #expect(keychain.value(for: credentialRef) == nil)
    }

    @Test("Eine gültige Adresse wird weiterhin gespeichert")
    func storesValidM3USecret() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let credentialRef = UUID()
        let sourceID = try await seedSource(container, credentialRef: credentialRef)
        let raw = "https://provider.example/playlist.m3u"
        let payload = PairingPayload(secretsBySourceID: [sourceID: Data(raw.utf8)])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: credentialRef)]

        let report = await store.store(payload: payload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .stored)
        #expect(keychain.value(for: credentialRef) == Data(raw.utf8))
    }

    @Test("Bei gesperrter Sitzung wird nichts geschrieben, jede Quelle zählt als nicht gespeichert")
    func writesNothingWithoutAuthorization() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: await lockedModel())

        let credentialRef = UUID()
        let sourceID = try await seedSource(container, credentialRef: credentialRef)
        let payload = PairingPayload(secretsBySourceID: [sourceID: Data("https://provider.example/playlist.m3u".utf8)])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: credentialRef)]

        let report = await store.store(payload: payload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .storeFailed)
        #expect(keychain.value(for: credentialRef) == nil)
    }

    @Test("Eine fehlende Quelle zählt als nicht gespeichert und bekommt kein Secret")
    func aMissingSourceReportsFailureAndWritesNoSecret() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let sourceID = UUID() // keine Zeile
        let credentialRef = UUID()
        let payload = PairingPayload(secretsBySourceID: [sourceID: Data("https://provider.example/p.m3u".utf8)])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: credentialRef)]

        let report = await store.store(payload: payload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .storeFailed)
        #expect(keychain.value(for: credentialRef) == nil, "Kein Secret für eine nicht existierende Quelle")
    }

    @Test("Ein gewähltes Ziel, das nicht mehr maßgeblich ist, scheitert für diese ID ohne Schreibzugriff")
    func row20_aSelectedTargetThatIsNoLongerAuthoritativeFailsWithoutAWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let authoritativeRef = UUID() // B: die Zeile trägt inzwischen diese Referenz
        let selectedRef = UUID() // A: die Auswahl der Kopplung kennt noch die alte
        let sourceID = try await seedSource(container, credentialRef: authoritativeRef)
        try keychain.save(credentialRef: authoritativeRef, secret: Data("https://alt.example/b.m3u".utf8))
        let payload = PairingPayload(secretsBySourceID: [sourceID: Data("https://provider.example/neu.m3u".utf8)])
        let descriptors = [PairingSourceDescriptor(sourceID: sourceID, credentialRef: selectedRef)]

        let report = await store.store(payload: payload, descriptors: descriptors, needed: [sourceID])

        #expect(report.dispositions[sourceID] == .storeFailed)
        #expect(keychain.value(for: authoritativeRef) == Data("https://alt.example/b.m3u".utf8), "B bleibt unverändert")
        #expect(keychain.value(for: selectedRef) == nil, "A wird nie angelegt")
    }
}

/// B-905 PR 8: Zieltypisierte Prüfung, EPG-Kopplung (Empfang + Sender), A30, B12 und Abschalttest.
@MainActor
@Suite struct EPGPairingHostedTests {
    private struct Passcode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func openModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: Passcode(), isOffered: false)
    }

    private func seedSource(_ container: ModelContainer, credentialRef: UUID) async throws -> UUID {
        try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Quelle", credentialRef: credentialRef)
    }

    private final class FakeCredentialStore: CredentialStoring, @unchecked Sendable {
        private var storage: [UUID: Data] = [:]
        func save(credentialRef: UUID, secret: Data) throws { storage[credentialRef] = secret }
        func load(credentialRef: UUID) throws -> Data {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
        func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
        func value(for credentialRef: UUID) -> Data? { storage[credentialRef] }
    }

    /// In-Memory-Ablage für `EPGAddressStore` in Hosted-Tests (kein echter Schlüsselbund nötig).
    private final class FakeEPGAccounts: EPGAddressAccountStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]
        func create(account: String, data: Data) throws {
            try lock.withLock {
                if storage[account] != nil { throw EPGAddressStoreError.versionExists }
                storage[account] = data
            }
        }
        func write(account: String, data: Data, local: Bool) throws { lock.withLock { storage[account] = data } }
        func read(account: String) throws -> Data {
            try lock.withLock {
                guard let data = storage[account] else { throw KeychainCredentialStoreError.notFound }
                return data
            }
        }
        func remove(account: String) throws { lock.withLock { storage.removeValue(forKey: account) } }
        func accounts() throws -> [String] { lock.withLock { Array(storage.keys) } }
    }

    private func makeEPGActions(
        container: ModelContainer,
        keychain: any CredentialStoring,
        epgStore: EPGAddressStore,
        offered: Bool
    ) -> EPGSourceActions {
        let repo = EPGSourceRepository(modelContainer: container, addressStore: epgStore)
        return EPGSourceActions(
            sources: repo,
            credentials: keychain,
            isAppleTV: true,
            isOffered: { offered },
            coordinator: nil
        )
    }

    private func seedEPGSource(
        _ container: ModelContainer,
        entryID: UUID = UUID(),
        versionID: UUID = UUID(),
        name: String = "Eigene EPG"
    ) throws -> (entryID: UUID, versionID: UUID) {
        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 100), displayName: name,
            addressVersionID: versionID, flag: true, sortIndex: 0
        ))
        try ctx.save()
        return (entryID, versionID)
    }

    @Test("Zieltypisierte Prüfung: Kreuz-Nutzlast zwischen M3U und Xtream wird abgelehnt")
    func rejectsCrossKindPlaylistPayloads() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let store = CredentialPairingStore(container: container, keychain: keychain, parental: openModel())

        let m3uRef = UUID()
        let m3uID = try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "M3U", credentialRef: m3uRef)
        let xtreamRef = UUID()
        let xtreamID = try await SourceRepository.make(modelContainer: container)
            .add(kind: .xtream, displayName: "Xtream", credentialRef: xtreamRef)

        let validXtream = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo", password: "secret", https: true
        ).encoded()
        let validM3U = Data("https://provider.example/playlist.m3u".utf8)

        let crossPayload = PairingPayload(secretsBySourceID: [m3uID: validXtream, xtreamID: validM3U])
        let descriptors = [
            PairingSourceDescriptor(sourceID: m3uID, credentialRef: m3uRef, kind: .m3uPlaylist),
            PairingSourceDescriptor(sourceID: xtreamID, credentialRef: xtreamRef, kind: .xtreamPlaylist)
        ]

        let report = await store.store(payload: crossPayload, descriptors: descriptors, needed: [m3uID, xtreamID])
        #expect(report.dispositions[m3uID] == .storeFailed)
        #expect(report.dispositions[xtreamID] == .storeFailed)
        #expect(keychain.value(for: m3uRef) == nil)
        #expect(keychain.value(for: xtreamRef) == nil)

        // Gegenprobe: passende Xtream-Nutzlast auf Xtream-Ziel wird gespeichert.
        let matching = await store.store(
            payload: PairingPayload(secretsBySourceID: [xtreamID: validXtream]),
            descriptors: descriptors,
            needed: [xtreamID]
        )
        #expect(matching.dispositions[xtreamID] == .stored)
        #expect(keychain.value(for: xtreamRef) == validXtream)
    }

    @Test("Abschalttest: geschlossener Schalter liest am Senderpfad kein EPG, verwirft EPG-Nutzlast und erhält Playlists")
    func p315ClosedGateIgnoresEPGSourcesOnReceiverAndSender() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let epgStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        let actions = makeEPGActions(container: container, keychain: keychain, epgStore: epgStore, offered: false)
        let store = CredentialPairingStore(
            container: container, keychain: keychain, parental: openModel(),
            epgSourcesOffered: false, epgActions: actions
        )

        let playlistRef = UUID()
        let playlistID = try await seedSource(container, credentialRef: playlistRef)
        let epg = try seedEPGSource(container, name: "EPG Eins")
        let descriptors = [PairingSourceDescriptor(sourceID: playlistID, credentialRef: playlistRef, kind: .m3uPlaylist)]

        let planAll = await store.prepareSession(descriptors: descriptors, scope: .all)
        #expect(planAll.neededSourceIDs == [playlistID])
        #expect(planAll.epgTargetsByWireID.isEmpty)
        let planSingle = await store.prepareSession(descriptors: descriptors, scope: .epgSource(epg.entryID))
        #expect(planSingle.isEmpty)
        #expect(planSingle.emptyReason == .epgGone)

        // Empfang bei geschlossenem Schalter: Playlist wird gespeichert, mitgeschickte EPG-Nutzlast bleibt folgenlos.
        let payload = PairingPayload(secretsBySourceID: [
            playlistID: Data("https://provider.example/p.m3u".utf8),
            epg.versionID: Data("https://epg.example.test/g.xml".utf8),
            epg.entryID: Data("https://epg.example.test/g.xml".utf8)
        ])
        let result = await store.store(payload: payload, descriptors: descriptors, plan: planAll)
        #expect(result.report.dispositions[playlistID] == .stored)
        #expect(result.storedPlaylistSourceIDs == [playlistID])
        #expect(try epgStore.versions(entryID: epg.entryID).isEmpty)

        // Sender-Abschalttest am realen `buildSnapshot`-Pfad mit beobachtbarem Leser: 0 EPG-Aufrufe, Playlist läuft weiter.
        let senderSources = try ModelContext(container).fetch(FetchDescriptor<Source>())
        var epgFetchCalls = 0
        var epgStoreCalls = 0
        let snapshot = EPGPairingSenderInventory.buildSnapshot(
            sources: senderSources,
            loadPlaylistSecret: { _ in Data("https://provider.example/p.m3u".utf8) },
            epgSourcesOffered: false,
            fetchEPGChanges: { epgFetchCalls += 1; return [] },
            makeEPGAddressStore: { epgStoreCalls += 1; return epgStore }
        )
        #expect(epgFetchCalls == 0)
        #expect(epgStoreCalls == 0)
        #expect(snapshot.availableSecrets == [playlistID: Data("https://provider.example/p.m3u".utf8)])
        #expect(EPGPairingSenderInventory.confirmationNames(for: [playlistID, epg.versionID], from: snapshot.displayEntries) == ["Quelle"])
    }

    @Test("P1-Integration: unterschiedliche CloudKit-Fassungen zwischen Sender und Empfänger werden nie falsch gespeichert")
    func p1DivergingCloudKitVersionsNeverStoreOldAddressUnderNewVersion() async throws {
        let entryID = UUID()
        let versionA = UUID()
        let versionB = UUID()

        // Gerät 1 (iPhone): Stand A mit alter Adresse; Gerät 2 (Apple TV): bereits Stand B ohne lokale Adresse.
        let phoneContainer = try ModelContainerFactory.makeInMemoryContainer()
        _ = try seedEPGSource(phoneContainer, entryID: entryID, versionID: versionA, name: "Nachrichten EPG")
        let phoneEPGStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        try phoneEPGStore.save(entryID: entryID, address: "https://alt.example.test/old.xml", version: versionA)

        let tvContainer = try ModelContainerFactory.makeInMemoryContainer()
        _ = try seedEPGSource(tvContainer, entryID: entryID, versionID: versionA, name: "Nachrichten EPG")
        let tvCtx = ModelContext(tvContainer)
        let tvAddr = EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.address.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 200), addressVersionID: versionB
        )
        tvCtx.insert(tvAddr)
        try tvCtx.save()

        let tvKeychain = FakeCredentialStore()
        let tvEPGStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        let tvStore = CredentialPairingStore(
            container: tvContainer, keychain: tvKeychain, parental: openModel(), epgSourcesOffered: true,
            epgActions: makeEPGActions(container: tvContainer, keychain: tvKeychain, epgStore: tvEPGStore, offered: true)
        )
        let phoneSnap: () -> EPGPairingSenderSnapshot = {
            EPGPairingSenderInventory.buildSnapshot(
                sources: [], loadPlaylistSecret: { _ in nil }, epgSourcesOffered: true,
                fetchEPGChanges: { (try? ModelContext(phoneContainer).fetch(FetchDescriptor<EPGSourceChange>())) ?? [] },
                makeEPGAddressStore: { phoneEPGStore }
            )
        }

        // Richtung 1: Sender=A, Empfänger=B → Schnittmenge leer.
        let tvPlanB = await tvStore.prepareSession(descriptors: [], scope: .epgSource(entryID))
        #expect(tvPlanB.neededSourceIDs == [versionB])
        #expect(PairingSelection.secretsToSend(needed: Set(tvPlanB.neededSourceIDs), available: phoneSnap().availableSecrets).isEmpty)

        // Richtung 2: Sender=B, Empfänger=A → ebenfalls keine Überschneidung.
        let phoneCtx = ModelContext(phoneContainer)
        let phoneAddr = EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.address.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 200), addressVersionID: versionB
        )
        phoneCtx.insert(phoneAddr)
        try phoneCtx.save()
        try phoneEPGStore.save(entryID: entryID, address: "https://neu.example.test/new.xml", version: versionB)
        let snapB = phoneSnap()
        #expect(PairingSelection.secretsToSend(needed: Set([versionA]), available: snapB.availableSecrets).isEmpty)

        // Richtung 3: Beide auf Fassung B → genau eine lokale Übernahme unter Fassung B.
        let toSendMatch = PairingSelection.secretsToSend(needed: Set(tvPlanB.neededSourceIDs), available: snapB.availableSecrets)
        #expect(toSendMatch == [versionB: Data("https://neu.example.test/new.xml".utf8)])
        #expect(EPGPairingSenderInventory.confirmationNames(for: Array(toSendMatch.keys), from: snapB.displayEntries) == ["Nachrichten EPG"])

        let result = await tvStore.store(payload: PairingPayload(secretsBySourceID: toSendMatch), descriptors: [], plan: tvPlanB)
        #expect(result.report.dispositions[versionB] == .stored)
        #expect(result.storedPlaylistSourceIDs.isEmpty)
        #expect(try tvEPGStore.load(entryID: entryID, version: versionB) == "https://neu.example.test/new.xml")
        #expect(try tvEPGStore.versions(entryID: entryID) == [versionB])
    }

    @Test("Offener Schalter: gemischte Sitzung speichert Playlist + EPG, startet Import nur für Playlist, lehnt EPG-JSON ab")
    func openGatePairsMixedPlaylistAndEPGAndValidatesEPGFormat() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let epgStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        let actions = makeEPGActions(container: container, keychain: keychain, epgStore: epgStore, offered: true)
        let store = CredentialPairingStore(
            container: container, keychain: keychain, parental: openModel(),
            epgSourcesOffered: true, epgActions: actions
        )

        let playlistRef = UUID()
        let playlistID = try await seedSource(container, credentialRef: playlistRef)
        let epgGood = try seedEPGSource(container, name: "EPG Gut")
        let epgBad = try seedEPGSource(container, name: "EPG JSON")

        let descriptors = [PairingSourceDescriptor(sourceID: playlistID, credentialRef: playlistRef, kind: .m3uPlaylist)]
        let plan = await store.prepareSession(descriptors: descriptors, scope: .all)
        #expect(Set(plan.neededSourceIDs) == Set([playlistID, epgGood.versionID, epgBad.versionID]))

        let singlePlan = await store.prepareSession(descriptors: descriptors, scope: .epgSource(epgGood.entryID))
        #expect(singlePlan.neededSourceIDs == [epgGood.versionID])

        let m3uJSON = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://provider.example/p.m3u", epgOverrideURL: "https://alt.example.test/g.xml"
        ))
        let payload = PairingPayload(secretsBySourceID: [
            playlistID: m3uJSON,
            epgGood.versionID: Data("https://epg.example.test/good.xml".utf8),
            epgBad.versionID: m3uJSON
        ])

        let result = await store.store(payload: payload, descriptors: descriptors, plan: plan)
        #expect(result.report.dispositions[playlistID] == .stored)
        #expect(result.report.dispositions[epgGood.versionID] == .stored)
        #expect(result.report.dispositions[epgBad.versionID] == .storeFailed)
        #expect(result.storedPlaylistSourceIDs == [playlistID], "EPG-Quelle startet nie den Playlist-Importer")
        #expect(try epgStore.load(entryID: epgGood.entryID, version: epgGood.versionID) == "https://epg.example.test/good.xml")
        #expect(try epgStore.versions(entryID: epgBad.entryID).isEmpty)
        let storedM3U = try #require(keychain.value(for: playlistRef))
        #expect(try ProviderAccess.m3uPayload(secret: storedM3U).epgOverrideURL == nil)
    }
}

private extension EPGPairingHostedTests {
    @Test("A30 & B12 im Store: bereits vorhandene EPG-Adresse wird nicht überschrieben; gelöschte Quelle ist undeliverable")
    func a30AlreadyPresentAndB12DeletedInCredentialPairingStore() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let epgStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        let store = CredentialPairingStore(
            container: container, keychain: keychain, parental: openModel(), epgSourcesOffered: true,
            epgActions: makeEPGActions(container: container, keychain: keychain, epgStore: epgStore, offered: true)
        )

        let epgPresent = try seedEPGSource(container, name: "Schon eingetragen")
        let epgDeleted = try seedEPGSource(container, name: "Unterwegs gelöscht")
        let plan = await store.prepareSession(descriptors: [], scope: .all)

        try epgStore.save(entryID: epgPresent.entryID, address: "https://manual.example.test/a.xml", version: epgPresent.versionID)
        let ctx = ModelContext(container)
        let delRow = EPGSourceChange(
            entryID: epgDeleted.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 150)
        )
        ctx.insert(delRow)
        try ctx.save()

        let payload = PairingPayload(secretsBySourceID: [
            epgPresent.versionID: Data("https://paired.example.test/a.xml".utf8),
            epgDeleted.versionID: Data("https://paired.example.test/b.xml".utf8)
        ])
        let result = await store.store(payload: payload, descriptors: [], plan: plan)

        #expect(result.report.dispositions[epgPresent.versionID] == .alreadyPresent)
        #expect(result.report.dispositions[epgDeleted.versionID] == .undeliverable)
        #expect(result.report.alreadyPresentCount == 1)
        #expect(result.report.undeliverableCount == 1)
        #expect(result.storedPlaylistSourceIDs.isEmpty)
        #expect(try epgStore.load(entryID: epgPresent.entryID, version: epgPresent.versionID) == "https://manual.example.test/a.xml")
        #expect(try epgStore.versions(entryID: epgDeleted.entryID).isEmpty)
    }

    @Test("Gezielte EPG-Sitzung trennt bereits vorhanden, gelöscht und unlesbaren Schlüsselbund")
    func targetedEPGSessionDistinguishesAlreadyPresentGoneAndUnreadable() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = FakeCredentialStore()
        let present = try seedEPGSource(container, name: "Vorhanden")
        let deleted = try seedEPGSource(container, name: "Gelöscht")
        let unreadable = try seedEPGSource(container, name: "Unlesbar")

        let baseStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)
        try baseStore.save(entryID: present.entryID, address: "https://ok.example.test/a.xml", version: present.versionID)
        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: deleted.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 150)
        ))
        try ctx.save()

        let store = CredentialPairingStore(
            container: container, keychain: keychain, parental: openModel(),
            epgSourcesOffered: true,
            epgActions: EPGSourceActions(
                sources: EPGSourceRepository(
                    modelContainer: container,
                    addressStore: UnreadableEPGStoreFake(base: baseStore, unreadableEntryID: unreadable.entryID)
                ),
                credentials: keychain, isAppleTV: true, isOffered: { true }, coordinator: nil
            )
        )

        #expect(await store.prepareSession(descriptors: [], scope: .epgSource(present.entryID)).emptyReason == .epgAlreadyPresent)
        #expect(await store.prepareSession(descriptors: [], scope: .epgSource(deleted.entryID)).emptyReason == .epgGone)
        #expect(await store.prepareSession(descriptors: [], scope: .epgSource(unreadable.entryID)).emptyReason == .epgUnreadable)
    }

    @Test("Senderseite bietet bei offenem Schalter lebende EPG-Adressen unter ihrer Fassung und löst Namen auf")
    func senderInventoryOffersLiveEPGAddressesAndNamesWhenOpen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let epgStore = EPGAddressStore(backend: FakeEPGAccounts(), allowsLocalOverwrite: true)

        let playlistRef = UUID()
        let playlistID = try await seedSource(container, credentialRef: playlistRef)
        let namedEPG = try seedEPGSource(container, name: "Sport EPG")
        let unnamedEPG = try seedEPGSource(container, name: "")
        let deletedEPG = try seedEPGSource(container, name: "Gelöscht")

        try epgStore.save(entryID: namedEPG.entryID, address: "https://epg.example.test/sport.xml", version: namedEPG.versionID)
        try epgStore.save(entryID: unnamedEPG.entryID, address: "https://epg.example.test/unnamed.xml", version: unnamedEPG.versionID)
        try epgStore.save(entryID: deletedEPG.entryID, address: "https://epg.example.test/deleted.xml", version: deletedEPG.versionID)

        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: deletedEPG.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 200)
        ))
        try ctx.save()

        let sources = try ctx.fetch(FetchDescriptor<Source>())
        let changes = try ctx.fetch(FetchDescriptor<EPGSourceChange>())
        let snapshot = EPGPairingSenderInventory.buildSnapshot(
            sources: sources,
            loadPlaylistSecret: { $0 == playlistRef ? Data("https://provider.example/p.m3u".utf8) : nil },
            epgSourcesOffered: true,
            fetchEPGChanges: { changes },
            makeEPGAddressStore: { epgStore }
        )

        #expect(snapshot.availableSecrets[playlistID] == Data("https://provider.example/p.m3u".utf8))
        #expect(snapshot.availableSecrets[namedEPG.versionID] == Data("https://epg.example.test/sport.xml".utf8))
        #expect(snapshot.availableSecrets[unnamedEPG.versionID] == Data("https://epg.example.test/unnamed.xml".utf8))
        #expect(snapshot.availableSecrets[deletedEPG.versionID] == nil)

        let names = EPGPairingSenderInventory.confirmationNames(
            for: [playlistID, namedEPG.versionID, unnamedEPG.versionID, deletedEPG.versionID],
            from: snapshot.displayEntries
        )
        #expect(names.contains("Quelle"))
        #expect(names.contains("Sport EPG"))
        #expect(names.count == 3, "Gelöschte Quelle taucht nicht im Bestätigungsdialog auf")
    }
}

private struct UnreadableEPGStoreFake: EPGAddressStoring {
    let base: EPGAddressStore
    let unreadableEntryID: UUID

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        entryID == unreadableEntryID ? .unreadable : base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] {
        if entryID == unreadableEntryID { throw EPGAddressStoreError.unreadable }
        return try base.versions(entryID: entryID)
    }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}
