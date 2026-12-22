import Foundation
import Testing
@testable import IPTVMetadata

/// Die Weitergabe des MDBList-Schlüssels per Kopplung (B-909 PR 4, Plan 8.2): Empfangsprüfung an der
/// Vertrauensgrenze und der Versand aus dem gespeicherten Schlüssel. Testschlüssel sind erfundene Zeichenketten.
@Suite struct MDBListKeyTransferTests {
    // MARK: - Empfangsprüfung

    @Test func aCleanKeyIsAccepted() {
        #expect(MDBListKeyConfiguration.receivedKey(from: Data(mdblistTestKey.utf8)) == mdblistTestKey)
        #expect(MDBListKeyConfiguration.receivedKey(from: Data("a".utf8)) == "a")
        let longest = String(repeating: "k", count: MDBListKeyConfiguration.maximumKeyLength)
        #expect(MDBListKeyConfiguration.receivedKey(from: Data(longest.utf8)) == longest)
    }

    /// Anders als die Eingabe am Gerät wird Leerraum **nicht** still abgeschnitten: Was die Gegenstelle schickt,
    /// muss schon sauber sein.
    @Test(arguments: [
        "", " ", "\n", " zzkey0testkey1only2fake3", "zzkey0testkey1only2fake3 ", "zzkey0testkey1only2fake3\n",
        "zzkey0 testkey", "umläut", "schlüssel", "key\u{0}null", "key\u{7F}del", "🔑key",
    ])
    func aDirtyKeyIsRejected(text: String) {
        #expect(MDBListKeyConfiguration.receivedKey(from: Data(text.utf8)) == nil)
    }

    @Test func anOversizedKeyIsRejected() {
        let tooLong = String(repeating: "k", count: MDBListKeyConfiguration.maximumKeyLength + 1)
        #expect(MDBListKeyConfiguration.receivedKey(from: Data(tooLong.utf8)) == nil)
        // Weit über der Grenze, ohne dass die Prüfung die Bytes erst dekodiert.
        #expect(MDBListKeyConfiguration.receivedKey(from: Data(repeating: 0x41, count: 1_000_000)) == nil)
    }

    @Test func nonUTF8BytesAreRejected() {
        #expect(MDBListKeyConfiguration.receivedKey(from: Data([0xFF, 0xFE, 0xFD])) == nil)
        #expect(MDBListKeyConfiguration.receivedKey(from: Data()) == nil)
    }

    @Test func transferDataIsTheKeyAndRefusesAnythingTheReceiverWouldRefuse() {
        #expect(MDBListKeyConfiguration.transferData(for: mdblistTestKey) == Data(mdblistTestKey.utf8))
        #expect(MDBListKeyConfiguration.transferData(for: " \(mdblistTestKey)") == nil)
        #expect(MDBListKeyConfiguration.transferData(for: "") == nil)
        // Hin und zurück.
        let data = MDBListKeyConfiguration.transferData(for: mdblistTestKey)
        #expect(data.flatMap { MDBListKeyConfiguration.receivedKey(from: $0) } == mdblistTestKey)
    }

    // MARK: - Versand aus dem Dienst

    @Test func theOfferAndTheKeyGoOutOnlyWhenOneIsConnected() async throws {
        let none = try MDBListServiceBed()
        #expect(await none.service.transferOffer() == nil)
        #expect(await none.service.storedKeyForTransfer(matching: "egal") == nil)

        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let offer = try #require(await bed.service.transferOffer())
        #expect(offer.username == "erfundener_nutzer")
        #expect(offer.proof == MDBListKeyConfiguration.fingerprint(of: mdblistTestKey))
        #expect(!offer.proof.contains(mdblistTestKey), "Der Nachweis ist nicht der Schlüssel.")
        #expect(await bed.service.storedKeyForTransfer(matching: offer.proof) == Data(mdblistTestKey.utf8))
    }

    /// A anzeigen, B einsetzen, A bestätigen: keine Nutzlast.
    @Test func aSwappedKeyIsNotSentUnderTheOldConfirmation() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let shownForA = try #require(await bed.service.transferOffer())

        bed.keychain.put("zzkey9otherkey8only7fake6") // iCloud: B ersetzt A
        #expect(await bed.service.storedKeyForTransfer(matching: shownForA.proof) == nil)
        // B bekommt eine eigene Bestätigung.
        let shownForB = try #require(await bed.service.transferOffer())
        #expect(shownForB.proof != shownForA.proof)
        #expect(await bed.service.storedKeyForTransfer(matching: shownForB.proof) == Data("zzkey9otherkey8only7fake6".utf8))
    }

    /// A anzeigen, A entfernen, A bestätigen: keine Nutzlast.
    @Test func aRemovedKeyIsNotSentUnderTheOldConfirmation() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let shownForA = try #require(await bed.service.transferOffer())

        bed.keychain.put(nil)
        #expect(await bed.service.storedKeyForTransfer(matching: shownForA.proof) == nil)
        #expect(await bed.service.transferOffer() == nil)
    }

    @Test func anUnchangedKeyIsSent() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let shown = try #require(await bed.service.transferOffer())
        #expect(await bed.service.storedKeyForTransfer(matching: shown.proof) == Data(mdblistTestKey.utf8))
        // Auch ein zweites Mal (die Bestätigung selbst verbraucht nichts).
        #expect(await bed.service.storedKeyForTransfer(matching: shown.proof) != nil)
    }

    @Test func aRejectedKeyIsNotOfferedNorSent() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let shown = try #require(await bed.service.transferOffer())
        bed.transport.setReply { _ in MDBListScriptedTransport.status(401) }
        await bed.service.refreshAccount()

        #expect(await bed.service.status() == .rejected)
        #expect(await bed.service.transferOffer() == nil)
        #expect(await bed.service.storedKeyForTransfer(matching: shown.proof) == nil)
    }

    @Test func aDisconnectedPhoneSendsNothing() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let shown = try #require(await bed.service.transferOffer())
        _ = await bed.service.disconnect()
        #expect(await bed.service.transferOffer() == nil)
        #expect(await bed.service.storedKeyForTransfer(matching: shown.proof) == nil)
    }

    // MARK: - Rücklauf einer ersetzten Kopplung (Empfangsseite)

    /// Kontoabruf blockiert, die Sitzung wird abgebrochen (neu anzeigen / abbrechen), die alte Antwort wird
    /// freigegeben: Schlüsselbund und Zustand bleiben unverändert.
    @Test func aCancelledConnectWithABlockedAccountCallChangesNothing() async throws {
        let bed = try MDBListServiceBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let service = bed.service
        let task = Task { await service.connect(mdblistTestKey) }
        await latch.waitForArrivals(1)
        task.cancel()
        await latch.open()
        let outcome = await task.value

        #expect(outcome == .superseded || outcome == .unreachable)
        #expect(bed.keychain.isEmpty)
        #expect(bed.generation == 0)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
        #expect(await bed.service.status() == .notConnected)
    }
}

#if DEBUG
/// Der Testmodus `-MDBListPreviewTransport` berührt keine echten App-Daten und fällt nie auf den echten Dienst
/// zurück.
@Suite(.serialized) struct MDBListPreviewIsolationTests {
    /// Roher Wert eines Schlüssels in `UserDefaults.standard`, damit er exakt wiederhergestellt werden kann.
    private struct RawBackup {
        let keys: [String]
        let values: [Any?]

        init(_ keys: [String], in defaults: UserDefaults) {
            self.keys = keys
            values = keys.map { defaults.object(forKey: $0) }
        }

        func restore(in defaults: UserDefaults) {
            for (key, value) in zip(keys, values) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
    }

    /// Echter Kontozustand in den regulären Einstellungen; `reconcile()`, Verbinden und Trennen im Testmodus
    /// (leerer Test-Schlüsselbund) lassen ihn unverändert. Der Test sichert die Rohwerte **aller** berührten Schlüssel
    /// und stellt sie exakt wieder her (`defer`, auch bei einem vorzeitigen Fehler); er löscht nie etwas, das schon da war.
    @Test func reconcileInPreviewModeLeavesTheRealAccountStateAndMarkersAlone() async throws {
        let standard = UserDefaults.standard
        let touched = [
            MDBListAccountStateStorage.key, MDBListService.lastSeenFingerprintKey, MDBListService.pendingCleanupKey,
            MDBListKeyConfiguration.keyGenerationKey
        ]
        let backup = RawBackup(touched, in: standard)
        defer { backup.restore(in: standard) }

        let proof = MDBListKeyConfiguration.fingerprint(of: mdblistTestKey)
        let realState = MDBListAccountState(fingerprint: proof)
        MDBListAccountStateStorage.write(realState, defaults: standard)
        standard.set(proof, forKey: MDBListService.lastSeenFingerprintKey)
        standard.removeObject(forKey: MDBListService.pendingCleanupKey)
        let generationBefore = standard.integer(forKey: MDBListKeyConfiguration.keyGenerationKey)

        let preview = try MDBListService.preview()
        await preview.reconcile()
        _ = await preview.connect(mdblistTestKey)
        _ = await preview.disconnect()

        #expect(MDBListAccountStateStorage.read(defaults: standard) == realState)
        #expect(standard.string(forKey: MDBListService.lastSeenFingerprintKey) == proof)
        #expect(standard.object(forKey: MDBListService.pendingCleanupKey) == nil)
        #expect(standard.integer(forKey: MDBListKeyConfiguration.keyGenerationKey) == generationBefore)
    }

    /// Die Wiederherstellung stellt vorhandene Rohwerte exakt wieder her.
    @Test func theBackupRestoresPreExistingRawValuesExactly() {
        let suite = "mdblist-backup-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data([1, 2, 3]), forKey: "a")
        let backup = RawBackup(["a", "b"], in: defaults)
        defaults.set(Data([9]), forKey: "a")
        defaults.set("neu", forKey: "b")
        backup.restore(in: defaults)
        #expect(defaults.data(forKey: "a") == Data([1, 2, 3]))
        #expect(defaults.object(forKey: "b") == nil)
    }

    @Test func thePreviewUsesItsOwnSuiteAndStartsEmpty() async throws {
        let suite = UserDefaults(suiteName: MDBListService.previewSuiteName)
        suite?.set("rest", forKey: "mdblistPreviewProbe")
        let service = try MDBListService.preview()
        #expect(suite?.object(forKey: "mdblistPreviewProbe") == nil)
        #expect(await service.status() == .notConnected)
        _ = await service.connect(mdblistTestKey)
        #expect(suite?.integer(forKey: MDBListKeyConfiguration.keyGenerationKey) == 1)
    }

    /// Beide Initialisierungsfehler enden ohne Dienst — kein Ersatz durch den echten Dienst oder `UserDefaults()`.
    @Test func aFailingSuiteEndsWithoutAService() {
        #expect(throws: MDBListService.PreviewError.suiteUnavailable) {
            _ = try MDBListService.preview(openSuite: { nil })
        }
    }

    @Test func aFailingContainerEndsWithoutAService() {
        struct Boom: Error {}
        #expect(throws: MDBListService.PreviewError.containerUnavailable) {
            _ = try MDBListService.preview(makeContainer: { throw Boom() })
        }
    }
}
#endif

/// „MDBList trennen“ nach der Bestätigung ist eine dauerhafte Aktion: Der Dienst führt sie zu Ende,
/// auch wenn die aufrufende Oberfläche weg ist. Nur der UI-Rücklauf wird verworfen (Aktionskennung in der Karte).
@Suite struct MDBListDurableDisconnectTests {
    @Test func aCancelledCallerStillDeletesTheKey() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        #expect(!bed.keychain.isEmpty)

        let service = bed.service
        let task = Task { await service.disconnect() }
        task.cancel() // die Oberfläche ist weg, bevor der Dienst drankommt
        let outcome = await task.value

        #expect(outcome == .disconnected)
        #expect(bed.keychain.isEmpty)
        #expect(await bed.service.status() == .notConnected)
    }
}
