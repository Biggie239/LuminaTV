import Foundation
import Testing
import IPTVModels
import IPTVSync
import IPTVPairing
@testable import IPTVPlayer_iOS

/// B-765 / B-905 PR 8 (Plan §7.5, §8 Nr. 14): `PairingSecretValidation` prüft empfangene
/// Kopplungs-Geheimnisse zieltypisiert für alle drei Zielarten (`.m3uPlaylist`, `.xtreamPlaylist`,
/// `.epgSource`) über alle drei Empfangspfade (`CredentialPairingStore.store`,
/// `TVSourceDetailScreen+Zugang.receiveCredential`, `TVDraftReceiveScreen.handleSourceDraft`).
@Suite struct PairingSecretValidationHostedTests {
    @Test func acceptsValidM3URawURLBytes() {
        #expect(PairingSecretValidation.isValidAddress(Data("https://provider.example/playlist.m3u".utf8)))
    }

    @Test func acceptsValidXtreamPayload() throws {
        let payload = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo", password: "secret", https: false
        ).encoded()
        #expect(PairingSecretValidation.isValidAddress(payload))
    }

    @Test func rejectsFileSchemeM3URawURLBytes() {
        #expect(PairingSecretValidation.isValidAddress(Data("file:///etc/passwd".utf8)) == false)
    }

    @Test func rejectsEmptyHostXtreamPayload() throws {
        let payload = try XtreamCredentialPayload(
            host: "", port: 8080, username: "demo", password: "secret", https: false
        ).encoded()
        #expect(PairingSecretValidation.isValidAddress(payload) == false)
    }

    @Test func rejectsBytesMatchingNeitherFormat() {
        #expect(PairingSecretValidation.isValidAddress(Data("not a url and not json".utf8)) == false)
    }

    // MARK: - B-905 PR 8: Zieltypisierte Prüfung für alle drei Zielarten

    @Test func mapsSourceKindToPairingTargetKind() {
        #expect(PairingSecretValidation.targetKind(for: .m3uURL) == .m3uPlaylist)
        #expect(PairingSecretValidation.targetKind(for: .xtream) == .xtreamPlaylist)
        #expect(PairingSecretValidation.targetKind(for: .stalker) == nil)
    }

    @Test func epgSourceAcceptsPlainHTTPAndHTTPSAndRejectsJSONAndOtherSchemes() throws {
        let httpsURL = Data("https://user:pass@epg.example.test/guide.xml.gz?token=1".utf8)
        let httpURL = Data("http://epg.example.test/guide.xml".utf8)
        let m3uV2JSON = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://provider.example/p.m3u", epgOverrideURL: "https://epg.example.test/g.xml"
        ))
        let xtreamJSON = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo", password: "secret", https: true
        ).encoded()

        #expect(PairingSecretValidation.isValidSecret(httpsURL, for: .epgSource))
        #expect(PairingSecretValidation.isValidSecret(httpURL, for: .epgSource))
        #expect(PairingSecretValidation.isValidSecret(m3uV2JSON, for: .epgSource) == false, "M3U-v2-JSON wird für EPG abgelehnt")
        #expect(PairingSecretValidation.isValidSecret(xtreamJSON, for: .epgSource) == false, "Xtream-JSON wird für EPG abgelehnt")
        #expect(PairingSecretValidation.isValidSecret(Data("{\"url\":\"https://epg.example.test\"}".utf8), for: .epgSource) == false)
        #expect(PairingSecretValidation.isValidSecret(Data("[\"https://epg.example.test\"]".utf8), for: .epgSource) == false)
        #expect(PairingSecretValidation.isValidSecret(Data("file:///etc/passwd".utf8), for: .epgSource) == false)
        #expect(PairingSecretValidation.isValidSecret(Data([0xFF, 0xFE]), for: .epgSource) == false)
    }

    @Test func playlistKindsRejectCrossKindPayloads() throws {
        let plainURL = Data("https://provider.example/playlist.m3u".utf8)
        let m3uV2JSON = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://provider.example/playlist.m3u", epgOverrideURL: ""
        ))
        let xtreamJSON = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo", password: "secret", https: false
        ).encoded()

        // M3U-Ziel: M3U erlaubt, Xtream-JSON abgelehnt.
        #expect(PairingSecretValidation.isValidSecret(plainURL, for: .m3uPlaylist))
        #expect(PairingSecretValidation.isValidSecret(m3uV2JSON, for: .m3uPlaylist))
        #expect(PairingSecretValidation.isValidSecret(xtreamJSON, for: .m3uPlaylist) == false)

        // Xtream-Ziel: Xtream-JSON erlaubt, M3U-URL und M3U-JSON abgelehnt.
        #expect(PairingSecretValidation.isValidSecret(xtreamJSON, for: .xtreamPlaylist))
        #expect(PairingSecretValidation.isValidSecret(plainURL, for: .xtreamPlaylist) == false)
        #expect(PairingSecretValidation.isValidSecret(m3uV2JSON, for: .xtreamPlaylist) == false)
    }

    @Test("Beide Einzelempfangspfade lehnen Kreuz-Nutzlasten vor jeder Mutation ab (inkl. Entwurf-Neuversuch)")
    @MainActor func singleReceivePathsRejectCrossKindPayloadsBeforeMutation() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let keychain = SingleReceiveFakeStore()
        let parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: SingleReceivePasscode(), isOffered: false)
        let funnel = SourceWriteJobs.funnel(parental: parental, container: container, store: keychain)

        let validM3U = Data("https://provider.example/p.m3u".utf8)
        let validXtream = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo", password: "secret", https: true
        ).encoded()

        let existingRef = UUID()
        let existingID = try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "M3U", credentialRef: existingRef)
        try keychain.save(credentialRef: existingRef, secret: validM3U)

        // 1. Bestehende Quelle (`TVSourceDetailScreen+Zugang`): Kreuzformat scheitert vor dem Trichter.
        #expect(throws: PairingSecretValidation.InvalidAddress.self) {
            _ = try PairingSecretValidation.preparedExistingSourceSecret(
                PairingDraftPayload(kind: .xtream, displayName: "X", secret: validXtream),
                sourceKind: .m3uURL, epgSourcesOffered: true
            )
        }
        #expect(throws: PairingSecretValidation.InvalidAddress.self) {
            _ = try PairingSecretValidation.preparedExistingSourceSecret(
                PairingDraftPayload(kind: .m3u, displayName: "M", secret: validM3U),
                sourceKind: .xtream, epgSourcesOffered: true
            )
        }
        #expect(keychain.value(for: existingRef) == validM3U, "Bestehendes Secret bleibt unberührt")

        // 2. Entwurfsempfang (`TVDraftReceiveScreen`): Neuanlage und Neuversuch nach Fehlimport lehnen Kreuzformat ab.
        #expect(throws: PairingSecretValidation.InvalidAddress.self) {
            _ = try PairingSecretValidation.validatedSourceDraft(
                from: PairingDraftPayload(kind: .m3u, displayName: "Neu", secret: validXtream), epgSourcesOffered: true
            )
        }
        #expect(throws: PairingSecretValidation.InvalidAddress.self) {
            _ = try PairingSecretValidation.validatedSourceDraft(
                from: PairingDraftPayload(kind: .xtream, displayName: "Neu", secret: validM3U), epgSourcesOffered: true
            )
        }
        let m3uWithLegacy = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://provider.example/neu.m3u", epgOverrideURL: "https://alt.example.test/g.xml"
        ))
        let validDraft = try #require(try PairingSecretValidation.validatedSourceDraft(
            from: PairingDraftPayload(kind: .m3u, displayName: "Neu", secret: m3uWithLegacy), epgSourcesOffered: true
        ))
        let draftSecret = try #require(validDraft.secret)
        #expect(try ProviderAccess.m3uPayload(secret: draftSecret).epgOverrideURL == nil)
        guard case .updated = await funnel.update(.init(id: existingID, displayName: "Neu", secret: draftSecret)) else {
            Issue.record("Gültiger Entwurf konnte nicht übernommen werden")
            return
        }
        #expect(keychain.value(for: existingRef) == draftSecret)
    }
}

private struct SingleReceivePasscode: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

private final class SingleReceiveFakeStore: CredentialStoring, @unchecked Sendable {
    private var storage: [UUID: Data] = [:]
    func save(credentialRef: UUID, secret: Data) throws { storage[credentialRef] = secret }
    func load(credentialRef: UUID) throws -> Data {
        guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
        return data
    }
    func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
    func value(for credentialRef: UUID) -> Data? { storage[credentialRef] }
}
