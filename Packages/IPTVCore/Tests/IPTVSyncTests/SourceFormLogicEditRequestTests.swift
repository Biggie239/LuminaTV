import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6d, Plan §24.7: Die Aufträge des M3U-Formulars an den Schreibtrichter.
@MainActor
@Suite struct SourceFormLogicEditRequestTests {
    private let oldPlaylist = "https://provider.example/alt.m3u"
    private let newPlaylist = "https://provider.example/neu.m3u"
    private let legacy = "https://legacy.example/guide.xml"
    private let arrived = "https://arrived.example/aus-icloud.xml"

    private func v1(_ playlist: String) -> Data { Data(playlist.utf8) }

    private func v2(_ playlist: String, _ override: String) throws -> Data {
        try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: override))
    }

    // MARK: - M-07 geschlossen wie heute (zuerst gegen die Basis geschrieben)

    /// Die Werte stehen hier ausgeschrieben, so wie `SourceEditView+Actions` sie vor PR 6d bildete:
    /// `secret != originalSecretData ? secret : nil` und `epgOverrideExpected` aus den echten Bytes.
    @Test func closedGateEditRequestMatchesTheBaseline() throws {
        let id = UUID()
        struct Case { let secret: Data; let loaded: Data?; let kind: SourceKind }
        let cases: [Case] = [
            Case(secret: v1(newPlaylist), loaded: v1(newPlaylist), kind: .m3uURL),
            Case(secret: v1(newPlaylist), loaded: v1(oldPlaylist), kind: .m3uURL),
            Case(secret: v1(newPlaylist), loaded: nil, kind: .m3uURL),
            Case(secret: try v2(newPlaylist, legacy), loaded: try v2(newPlaylist, legacy), kind: .m3uURL),
            Case(secret: v1(oldPlaylist), loaded: try v2(oldPlaylist, legacy), kind: .m3uURL),
            Case(secret: try v2(oldPlaylist, legacy), loaded: v1(oldPlaylist), kind: .m3uURL),
            Case(secret: Data("{\"host\":\"h\"}".utf8), loaded: Data("{\"host\":\"h\"}".utf8), kind: .xtream),
            Case(secret: Data("{\"host\":\"h\"}".utf8), loaded: v1(oldPlaylist), kind: .xtream)
        ]
        for entry in cases {
            let request = SourceFormLogic.editRequest(
                id: id, displayName: "Name", kind: entry.kind, secret: entry.secret,
                loadedSecret: entry.loaded, epgSourcesOffered: false
            )
            #expect(request.id == id)
            #expect(request.displayName == "Name")
            #expect(request.secret == (entry.secret != entry.loaded ? entry.secret : nil))
            #expect(request.epgOverrideExpected == ProviderAccess.overrideExpected(secret: entry.secret))
            #expect(request.expectedCredentialRef == nil)
            #expect(request.carryLegacyEPGAddress == false)
        }
    }

    @Test func closedGateCreateDraftMatchesTheBaseline() throws {
        for secret in [v1(oldPlaylist), try v2(oldPlaylist, legacy)] {
            let draft = SourceFormLogic.createDraft(
                kind: .m3uURL, displayName: "Name", secret: secret, epgSourcesOffered: false
            )
            #expect(draft.kind == .m3uURL)
            #expect(draft.displayName == "Name")
            #expect(draft.secret == secret)
            #expect(draft.epgOverrideExpected == ProviderAccess.overrideExpected(secret: secret))
        }
    }

    // MARK: - Gerüst für die offenen Wege

    private struct Setup {
        let rig: FunnelRig
        let source: SourceSnapshot
        let ref: UUID
    }

    /// Eine M3U-Quelle mit gesetztem Marker und der Nutzlast `stored` im Zugangsspeicher.
    private func setup(stored: Data?, marker: Bool = true) async throws -> Setup {
        let rig = try FunnelRig()
        let source = try await rig.seed(name: "Playlist", secret: "x", kind: .m3uURL)
        let ref = try #require(source.credentialRef)
        if let stored { try rig.store.save(credentialRef: ref, secret: stored) } else { rig.store.delete(credentialRef: ref) }
        if marker {
            let context = ModelContext(rig.container)
            for row in try context.fetch(FetchDescriptor<Source>()) { row.epgOverrideSetAt = epgT0 }
            try context.save()
        }
        return Setup(rig: rig, source: source, ref: ref)
    }

    /// Der Auftrag des offenen Formulars: Es kodiert nur die Playlist-Adresse (kein Altfeld).
    private func openRequest(
        _ setup: Setup, name: String, playlist: String, loaded: Data?
    ) throws -> SourceEditRequest {
        let entered = try #require(SourceFormLogic.encodeSecret(
            kind: .m3uURL, playlistURL: playlist, serverURL: "", username: "", password: ""
        ))
        return SourceFormLogic.editRequest(
            id: setup.source.id, displayName: name, kind: .m3uURL, secret: entered,
            loadedSecret: loaded, epgSourcesOffered: true
        )
    }

    private func payload(_ data: Data?) throws -> M3UCredentialPayload {
        try ProviderAccess.m3uPayload(secret: try #require(data))
    }

    // MARK: - M-01 bis M-06

    @Test func aLateLegacyAddressSurvivesAnEditOfThePlaylistAddress() async throws {
        let opened = try v2(oldPlaylist, legacy)
        let fixture = try await setup(stored: opened)
        // Während das Formular offen ist, trifft aus iCloud eine andere Altadresse ein.
        try fixture.rig.store.save(credentialRef: fixture.ref, secret: try v2(oldPlaylist, arrived))

        let request = try openRequest(fixture, name: "Playlist", playlist: newPlaylist, loaded: opened)
        #expect(request.carryLegacyEPGAddress)
        #expect(request.epgOverrideExpected == nil)
        let result = await fixture.rig.funnel.update(request)

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        let written = try payload(fixture.rig.store.value(fixture.ref))
        #expect(written.playlistURL == newPlaylist)
        #expect(written.epgOverrideURL == arrived, "im Tor neu gelesen, nicht die beim Öffnen geladene")
        #expect(snapshot.epgOverrideSetAt == epgT0, "der Marker bleibt unberührt")
    }

    @Test(arguments: [false, true])
    func renamingWritesNoPayloadAndKeepsTheMarker(withLegacyAddress: Bool) async throws {
        let stored = withLegacyAddress ? try v2(oldPlaylist, legacy) : v1(oldPlaylist)
        let fixture = try await setup(stored: stored)
        let savesBefore = fixture.rig.store.saveCount

        let request = try openRequest(fixture, name: "Umbenannt", playlist: oldPlaylist, loaded: stored)
        #expect(request.secret == nil, "unveränderte Playlist-Adresse: keine Nutzlast")
        let result = await fixture.rig.funnel.update(request)

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(snapshot.displayName == "Umbenannt")
        #expect(fixture.rig.store.value(fixture.ref) == stored, "Byte für Byte unverändert")
        #expect(fixture.rig.store.saveCount == savesBefore)
        #expect(snapshot.epgOverrideSetAt == epgT0)
    }

    @Test func aMissingPayloadIsWrittenAsEntered() async throws {
        let fixture = try await setup(stored: nil)
        let request = try openRequest(fixture, name: "Playlist", playlist: newPlaylist, loaded: nil)
        #expect(request.secret == v1(newPlaylist), "Nutzlast nicht ladbar: Eingabe schreiben")

        let result = await fixture.rig.funnel.update(request)

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(fixture.rig.store.value(fixture.ref) == v1(newPlaylist))
        #expect(snapshot.epgOverrideSetAt == epgT0, "der Marker bleibt auch hier unberührt")
    }

    @Test func anAdoptedPlaylistIsNeverTouchedByTheForm() async throws {
        let adopted = try AdoptionFixture(playlistURL: oldPlaylist)
        let opened = try adopted.payloadBytes()
        try await adopted.adoption.adopt(playlist: adopted.playlist, action: .rename("Mein Guide"))
        let rowsBefore = try await adopted.rows()
        let fieldsBefore = try adopted.sourceFields()
        let funnel = SourceMutationFunnel(
            container: adopted.container, store: adopted.credentials, proceed: { true }
        )
        let entered = try #require(SourceFormLogic.encodeSecret(
            kind: .m3uURL, playlistURL: oldPlaylist, serverURL: "", username: "", password: ""
        ))

        // Nur umbenennen: keine Nutzlast, keine Listenzeile.
        let rename = SourceFormLogic.editRequest(
            id: adopted.playlist.id, displayName: "Neuer Name", kind: .m3uURL, secret: entered,
            loadedSecret: opened, epgSourcesOffered: true
        )
        guard case .updated = await funnel.update(rename) else { Issue.record("erwartet updated"); return }
        #expect(try adopted.payloadBytes() == opened)

        // Playlist-Adresse ändern: die Altadresse bleibt, die Liste bleibt.
        let change = try #require(SourceFormLogic.encodeSecret(
            kind: .m3uURL, playlistURL: newPlaylist, serverURL: "", username: "", password: ""
        ))
        let address = SourceFormLogic.editRequest(
            id: adopted.playlist.id, displayName: "Neuer Name", kind: .m3uURL, secret: change,
            loadedSecret: opened, epgSourcesOffered: true
        )
        guard case .updated(let snapshot) = await funnel.update(address) else { Issue.record("erwartet updated"); return }
        let written = try payload(try adopted.payloadBytes())
        #expect(written.playlistURL == newPlaylist)
        #expect(written.epgOverrideURL == AdoptionFixture.legacyAddress, "die Altadresse bleibt in der Nutzlast")
        #expect(snapshot.epgOverrideSetAt == adopted.playlist.epgOverrideSetAt, "der Marker bleibt")
        let rowsAfter = try await adopted.rows()
        #expect(rowsAfter.count == rowsBefore.count, "das Formular fügt keine Änderungszeile ein")
        #expect(try adopted.sourceFields().count == fieldsBefore.count)
    }

    @Test func aNewPlaylistNeverSetsTheMarkerWhenOffered() async throws {
        let rig = try FunnelRig()
        for secret in [v1(newPlaylist), try v2(newPlaylist, legacy)] {
            let draft = SourceFormLogic.createDraft(
                kind: .m3uURL, displayName: "Neu", secret: secret, epgSourcesOffered: true
            )
            #expect(draft.epgOverrideExpected == nil)
            guard case .created(let snapshot) = await rig.funnel.create(draft) else {
                Issue.record("erwartet created"); return
            }
            #expect(snapshot.epgOverrideSetAt == nil)
        }
        // Gegenprobe: geschlossen setzt eine Übersteuerung den Marker wie bisher.
        let closed = SourceFormLogic.createDraft(
            kind: .m3uURL, displayName: "Alt", secret: try v2(newPlaylist, legacy), epgSourcesOffered: false
        )
        guard case .created(let snapshot) = await rig.funnel.create(closed) else { Issue.record("erwartet created"); return }
        #expect(snapshot.epgOverrideSetAt != nil)
    }

    @Test func theOpenFormNeverProbes() {
        for kind in [SourceKind.m3uURL, .xtream, .stalker] {
            #expect(!SourceFormLogic.probesLegacyEPGField(kind: kind, epgSourcesOffered: true))
        }
        #expect(SourceFormLogic.probesLegacyEPGField(kind: .m3uURL, epgSourcesOffered: false), "geschlossen wie heute")
        #expect(!SourceFormLogic.probesLegacyEPGField(kind: .xtream, epgSourcesOffered: false))
        #expect(!SourceFormLogic.showsLegacyEPGField(epgSourcesOffered: true))
        #expect(SourceFormLogic.showsLegacyEPGField(epgSourcesOffered: false))
        #expect(!SourceFormLogic.loadsLegacyEPGAddressIntoForm(epgSourcesOffered: true))
        #expect(SourceFormLogic.loadsLegacyEPGAddressIntoForm(epgSourcesOffered: false))
    }

    /// Das offene Formular kodiert den Auftrag nie aus einem Altfeld: Ein Xtream-Auftrag bleibt wie heute.
    @Test func anXtreamEditStaysAsItIsWhenOffered() throws {
        let xtream = Data("{\"host\":\"h\",\"port\":80}".utf8)
        let request = SourceFormLogic.editRequest(
            id: UUID(), displayName: "X", kind: .xtream, secret: xtream, loadedSecret: Data("anders".utf8),
            epgSourcesOffered: true
        )
        #expect(request.secret == xtream)
        #expect(request.carryLegacyEPGAddress == false)
        #expect(request.epgOverrideExpected == false)
    }

    // MARK: - M-09, M-10

    @Test func anUnreadableKeychainStopsTheEditBeforeAnyChange() async throws {
        let stored = try v2(oldPlaylist, legacy)
        let fixture = try await setup(stored: stored)
        fixture.rig.store.markUnreadable(fixture.ref)
        let savesBefore = fixture.rig.store.saveCount

        let request = try openRequest(fixture, name: "Neu", playlist: newPlaylist, loaded: stored)
        let result = await fixture.rig.funnel.update(request)

        #expect(result == .failed)
        #expect(fixture.rig.store.saveCount == savesBefore, "vor jeder Mutation abgebrochen")
        #expect(fixture.rig.store.value(fixture.ref) == stored)
        #expect(try await fixture.rig.name(fixture.source.id) == "Playlist", "auch die Zeile bleibt")
    }

    @Test func aFailedRollbackIsReportedAndTheMarkerStaysUntouched() async throws {
        let stored = try v2(oldPlaylist, legacy)
        let fixture = try await setup(stored: stored)
        await fixture.rig.repo.setInjectedFailure(.applyEdit)
        fixture.rig.store.allowSaves(1) // die neue Nutzlast gelingt, das Zurückschreiben der alten nicht

        let request = try openRequest(fixture, name: "Neu", playlist: newPlaylist, loaded: stored)
        let result = await fixture.rig.funnel.update(request)

        #expect(result == .rollbackFailed)
        let context = ModelContext(fixture.rig.container)
        let markers = try context.fetch(FetchDescriptor<Source>()).map(\.epgOverrideSetAt)
        #expect(markers == [epgT0])
    }
}
