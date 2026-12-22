import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4, Plan §5.4 und A27 (vorbereitend, soweit ohne Formular möglich): Beim Sichern einer neuen
/// Nutzlast wird die Altadresse **neu gelesen** und wandert mit; Umbenennen schreibt nie die Nutzlast;
/// der Marker bleibt in allen Fällen unberührt.
@MainActor
@Suite struct LegacyEPGAddressCarryTests {
    private let oldPlaylist = "https://provider.example/alt.m3u"
    private let newPlaylist = "https://provider.example/neu.m3u"
    private let stale = "https://stale.example/beim-oeffnen.xml"
    private let arrived = "https://arrived.example/aus-icloud.xml"

    private func secret(_ playlist: String, _ override: String?) throws -> Data {
        try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: override))
    }

    private func payload(_ data: Data?) throws -> M3UCredentialPayload {
        try ProviderAccess.m3uPayload(secret: try #require(data))
    }

    // MARK: - Die reine Funktion

    @Test func theStoredLegacyAddressWinsOverTheStaleOneAndTheNewPlaylistIsKept() throws {
        let merged = LegacyEPGAddressCarry.merging(try secret(newPlaylist, stale), over: try secret(oldPlaylist, arrived))
        let result = try payload(merged)
        #expect(result.playlistURL == newPlaylist)
        #expect(result.epgOverrideURL == arrived)
    }

    @Test func aPlainPlaylistSecretGainsTheStoredLegacyAddress() throws {
        let merged = LegacyEPGAddressCarry.merging(Data(newPlaylist.utf8), over: try secret(oldPlaylist, arrived))
        let result = try payload(merged)
        #expect(result.playlistURL == newPlaylist)
        #expect(result.epgOverrideURL == arrived)
        #expect(result.version == 2)
    }

    @Test func withoutAStoredLegacyAddressTheInputIsWrittenAsEntered() throws {
        let entered = try secret(newPlaylist, stale)
        #expect(LegacyEPGAddressCarry.merging(entered, over: nil) == entered, "Nutzlast fehlt")
        #expect(LegacyEPGAddressCarry.merging(entered, over: Data(oldPlaylist.utf8)) == entered, "keine Altadresse")
        #expect(LegacyEPGAddressCarry.merging(entered, over: Data("kein m3u".utf8)) == entered, "keine M3U-Nutzlast")
        let xtream = Data(#"{"host":"h","port":80,"username":"u","password":"p","https":false}"#.utf8)
        #expect(LegacyEPGAddressCarry.merging(xtream, over: try secret(oldPlaylist, arrived)) == xtream, "Xtream läuft durch")
    }

    // MARK: - Im Trichter

    private struct M3URig {
        let rig: FunnelRig
        let source: SourceSnapshot
        let ref: UUID
    }

    private func m3uRig(stored: Data?, marker: Bool = true) async throws -> M3URig {
        let rig = try FunnelRig()
        let source = try await rig.seed(name: "Playlist", secret: "x", kind: .m3uURL)
        let ref = try #require(source.credentialRef)
        if let stored { try rig.store.save(credentialRef: ref, secret: stored) } else { rig.store.delete(credentialRef: ref) }
        if marker {
            let context = ModelContext(rig.container)
            for row in try context.fetch(FetchDescriptor<Source>()) { row.epgOverrideSetAt = epgT0 }
            try context.save()
        }
        return M3URig(rig: rig, source: source, ref: ref)
    }

    @Test func aLegacyAddressThatArrivedWhileTheFormWasOpenSurvivesTheSave() async throws {
        let setup = try await m3uRig(stored: try secret(oldPlaylist, arrived))
        let (rig, source, ref) = (setup.rig, setup.source, setup.ref)

        let result = await rig.funnel.update(.init(
            id: source.id, displayName: nil, secret: try secret(newPlaylist, stale), carryLegacyEPGAddress: true
        ))

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        let written = try payload(rig.store.value(ref))
        #expect(written.playlistURL == newPlaylist)
        #expect(written.epgOverrideURL == arrived, "der gerade gespeicherte Stand, nicht der beim Öffnen geladene")
        #expect(snapshot.epgOverrideSetAt == epgT0, "der Marker bleibt unberührt")
    }

    @Test func withoutTheFlagTheBehaviourIsUnchanged() async throws {
        let setup = try await m3uRig(stored: try secret(oldPlaylist, arrived))
        let (rig, source, ref) = (setup.rig, setup.source, setup.ref)

        _ = await rig.funnel.update(.init(id: source.id, displayName: nil, secret: try secret(newPlaylist, stale)))

        #expect(try payload(rig.store.value(ref)).epgOverrideURL == stale, "ab Werk schreibt der Trichter die Eingabe")
    }

    @Test func aMissingPayloadIsWrittenAsEnteredAndLeavesTheMarkerAlone() async throws {
        let setup = try await m3uRig(stored: nil)
        let (rig, source, ref) = (setup.rig, setup.source, setup.ref)
        let entered = try secret(newPlaylist, nil)

        let result = await rig.funnel.update(.init(
            id: source.id, displayName: nil, secret: entered, carryLegacyEPGAddress: true
        ))

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(rig.store.value(ref) == entered)
        #expect(snapshot.epgOverrideSetAt == epgT0)
    }

    @Test func renamingNeverWritesThePayloadOrTheMarker() async throws {
        let stored = try secret(oldPlaylist, arrived)
        let setup = try await m3uRig(stored: stored)
        let (rig, source, ref) = (setup.rig, setup.source, setup.ref)
        let savesBefore = rig.store.saveCount

        let result = await rig.funnel.update(.init(id: source.id, displayName: "Umbenannt", secret: nil))

        guard case .updated(let snapshot) = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(snapshot.displayName == "Umbenannt")
        #expect(rig.store.value(ref) == stored, "die Nutzlast bleibt Byte für Byte")
        #expect(rig.store.saveCount == savesBefore, "kein Schreibvorgang")
        #expect(snapshot.epgOverrideSetAt == epgT0)
    }
}
