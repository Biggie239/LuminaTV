import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct SourceRepositoryTests {
    @Test func addInsertsSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)

        try await repo.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        #expect(try await repo.count() == 1)
    }

    @Test func addDeduplicatesExactDuplicate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let ref = UUID()

        let firstID = try await repo.add(kind: .xtream, displayName: "A", credentialRef: ref)
        let secondID = try await repo.add(kind: .xtream, displayName: "A", credentialRef: ref)

        #expect(try await repo.count() == 1)
        #expect(firstID == secondID)
    }

    @Test func deleteRemovesSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)

        let id = try await repo.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await repo.delete(id: id)

        #expect(try await repo.count() == 0)
    }

    @Test func renameAendertNurDisplayName() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository.make(modelContainer: container)
        let ref = UUID()
        let id = try await repo.add(kind: .xtream, displayName: "Alt", credentialRef: ref)

        try await repo.applyEdit(id: id, displayName: "Neu", epgOverrideExpected: nil)

        let snapshot = try #require(try await repo.source(id: id))
        #expect(snapshot.displayName == "Neu")
        #expect(snapshot.kind == .xtream)
        #expect(snapshot.credentialRef == ref)
    }

    /// B-409: `SourceRepository.markRefreshed` selbst ist entfallen (der einzige Aufrufer,
    /// `ImportFlowController`, schreibt seit B-409 den geräte-lokalen Stempel via
    /// `ChannelCacheRepository.markRefreshed(sourceID:at:)`, siehe dortige Tests) — das Feld
    /// `Source.lastRefreshedAt` bleibt aber am Modell (CloudKit erlaubt nur additive Änderungen)
    /// und wird weiterhin per Direktzugriff gesetzt/kopiert, siehe Test unten.
    @Test func snapshotCopyingTraegtLastRefreshedAt() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let source = Source(kind: .xtream, displayName: "A", credentialRef: UUID())
        source.lastRefreshedAt = date

        let snapshot = SourceSnapshot(copying: source)

        #expect(snapshot.lastRefreshedAt == date)
    }

    // MARK: - T1 (Nachtrag zur Arbeitsliste PR 4): `rename` lässt den B-733-Marker unangetastet,
    // `updateDetails` setzt und löscht ihn. Genau dafür wurde die Aufteilung in Punkt 8 gemacht —
    // vorher stand hier ein ausdrücklich ignorierter Parameter, ungetestet.

    @Test func renameLeavesOverrideMarkerUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository.make(modelContainer: container)
        let id = try await repo.add(kind: .m3uURL, displayName: "Alt", credentialRef: UUID())
        try await repo.applyEdit(id: id, displayName: "Alt", epgOverrideExpected: true)
        let markerBeforeRename = try #require(try await repo.source(id: id)).epgOverrideSetAt

        try await repo.applyEdit(id: id, displayName: "Neu", epgOverrideExpected: nil)

        let snapshot = try #require(try await repo.source(id: id))
        #expect(snapshot.displayName == "Neu")
        #expect(snapshot.epgOverrideSetAt == markerBeforeRename)
    }

    @Test func updateDetailsWithExpectedTrueSetsMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository.make(modelContainer: container)
        let id = try await repo.add(kind: .m3uURL, displayName: "A", credentialRef: UUID())

        try await repo.applyEdit(id: id, displayName: "A", epgOverrideExpected: true)

        let snapshot = try #require(try await repo.source(id: id))
        #expect(snapshot.epgOverrideSetAt != nil)
    }

    @Test func updateDetailsWithExpectedFalseClearsMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository.make(modelContainer: container)
        let id = try await repo.add(kind: .m3uURL, displayName: "A", credentialRef: UUID())
        try await repo.applyEdit(id: id, displayName: "A", epgOverrideExpected: true)
        #expect(try #require(try await repo.source(id: id)).epgOverrideSetAt != nil)

        try await repo.applyEdit(id: id, displayName: "A", epgOverrideExpected: false)

        let snapshot = try #require(try await repo.source(id: id))
        #expect(snapshot.epgOverrideSetAt == nil)
    }

    /// Punkt 9 (Arbeitsliste PR 4): das Feld bedeutet „gesetzt am", nicht „zuletzt gespeichert" —
    /// ein wiederholtes `updateDetails` mit unverändert `true` darf den Zeitstempel NICHT
    /// anfassen (sonst löst ein reines Umbenennen eine CloudKit-Änderung ohne Tatsachenänderung
    /// aus).
    @Test func updateDetailsKeepsExistingTimestampOnRepeatedTrue() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository.make(modelContainer: container)
        let id = try await repo.add(kind: .m3uURL, displayName: "A", credentialRef: UUID())
        try await repo.applyEdit(id: id, displayName: "A", epgOverrideExpected: true)
        let firstSnapshot = try #require(try await repo.source(id: id))
        let firstStamp = try #require(firstSnapshot.epgOverrideSetAt)

        try await repo.applyEdit(id: id, displayName: "B", epgOverrideExpected: true)

        let secondSnapshot = try #require(try await repo.source(id: id))
        let secondStamp = try #require(secondSnapshot.epgOverrideSetAt)
        #expect(secondStamp == firstStamp)
    }

    // MARK: - T2 (Nachtrag zur Arbeitsliste PR 4): Rundlauf Setzen → Leeren über den echten
    // Speicherweg (`AddSourceService.updateSecret` + `SourceRepository.updateDetails`, exakt die
    // Sequenz aus `SourceEditView+Actions.saveEditedSource`) — sichert Punkt 3 ab: Secret-Bytes
    // und Marker dürfen nach dem Leeren nie auseinanderlaufen.

    @Test func realSaveRoundTripSetThenClearKeepsSecretAndMarkerConsistent() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)
        let playlist = "https://provider.example/get.php?username=demo&password=secret"
        let override = "https://provider.example/xmltv.php?username=demo&password=secret"

        let withOverride = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: override))
        let id = try await service.addSource(kind: .m3uURL, displayName: "Quelle", secret: withOverride)
        try await repository.applyEdit(
            id: id, displayName: "Quelle", epgOverrideExpected: ProviderAccess.overrideExpected(secret: withOverride)
        )

        var snapshot = try #require(try await repository.source(id: id))
        let credentialRef = try #require(snapshot.credentialRef)
        #expect(snapshot.epgOverrideSetAt != nil)
        #expect(store.value(for: credentialRef) == withOverride)

        // Nutzer leert das Feld erneut — derselbe Weg wie `saveEditedSource`: Secret zuerst,
        // dann der Marker, beide aus DENSELBEN neuen Bytes abgeleitet.
        let cleared = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: ""))
        try service.updateSecret(credentialRef: credentialRef, secret: cleared)
        try await repository.applyEdit(
            id: id, displayName: "Quelle", epgOverrideExpected: ProviderAccess.overrideExpected(secret: cleared)
        )

        snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt == nil)
        #expect(store.value(for: credentialRef) == Data(playlist.utf8))
    }

    /// T5 (Nutzerentscheid 2026-08-21, kehrt Punkt 4 um): pinnt die tatsächliche Sequenz von
    /// `TVAddSourceFormScreen.createNewAndImport`/`resubmitAfterEdit` UND
    /// `TVDraftReceiveScreen.handleSourceDraft` fest — beide rufen seit dem Nutzerentscheid nur
    /// noch `AddSourceService.addSource`/`updateSecret` + `SourceRepository.rename`, NIE
    /// `updateDetails`. Ein empfangener/eingegebener v2-Draft mit Übersteuerung erzeugt auf tvOS
    /// also eine Quelle mit Übersteuerung IM SECRET, aber `epgOverrideSetAt == nil` — die
    /// Übersteuerung bleibt bewusst gerätelokal (Architekturregel 4, B-517).
    @Test func tvOSAddSourceSequenceNeverSetsMarkerEvenWithOverridePayload() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)
        let secretWithOverride = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://provider.example/playlist.m3u",
            epgOverrideURL: "https://provider.example/xmltv.php"
        ))

        // 1:1 zur tvOS-Sequenz: addSource, dann NUR rename (kein updateDetails).
        let id = try await service.addSource(kind: .m3uURL, displayName: "Am Fernseher", secret: secretWithOverride)
        try await repository.applyEdit(id: id, displayName: "Am Fernseher", epgOverrideExpected: nil)

        let snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt == nil)
        let credentialRef = try #require(snapshot.credentialRef)
        #expect(try ProviderAccess.m3uPayload(secret: try #require(store.value(for: credentialRef))).epgOverrideURL != nil)
    }

    /// Pinnt die SEQUENZ von
    /// `TVSourceEPGScreen.save(for:)` fest, ohne die View zu hosten: `updateSecret` auf einer
    /// BESTEHENDEN Quelle, nie `updateDetails`. Hier: Marker sitzt bereits (simuliert ein iPhone,
    /// das die Übersteuerung gesetzt hat, CloudKit-gespiegelt), der Nutzer leert das Feld am
    /// Fernseher. Nutzerentscheid 2026-08-22 (Weg 2): Speichern bleibt erlaubt, schreibt
    /// v1-Bytes, der Marker bleibt UNVERÄNDERT — kein stilles `updateDetails`, keine Änderung an
    /// `M3UEPGAddressResolution`.
    @Test func tvOSSaveSequenceClearingOverrideWithExistingMarkerLeavesMarkerUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)
        let playlist = "https://provider.example/playlist.m3u"
        let secretWithOverride = try #require(M3UCredentialPayload.secretData(
            playlistURL: playlist, epgOverrideURL: "https://provider.example/xmltv.php"
        ))

        let id = try await service.addSource(kind: .m3uURL, displayName: "Quelle", secret: secretWithOverride)
        // Simuliert das iPhone: NUR `updateDetails` setzt hier den Marker, wie auf iOS.
        try await repository.applyEdit(id: id, displayName: "Quelle", epgOverrideExpected: true)
        var snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt != nil)
        let credentialRef = try #require(snapshot.credentialRef)

        // 1:1 zu `TVSourceEPGScreen.save(for:)`: neue Bytes aus geleertem Feld, `updateSecret`
        // unter DERSELBEN `credentialRef`, KEIN `updateDetails`-Aufruf.
        let clearedSecret = try #require(
            M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: "")
        )
        try service.updateSecret(credentialRef: credentialRef, secret: clearedSecret)

        #expect(store.value(for: credentialRef) == Data(playlist.utf8))
        snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt != nil, "Nutzerentscheid 2026-08-22: tvOS darf den Marker nie anfassen.")
    }

    /// Gegenprobe zu obigem Test: dieselbe Sequenz OHNE zuvor gesetzten Marker — Marker bleibt
    /// `nil`, v1-Bytes werden geschrieben, wie beim Anlegen ohne Übersteuerung.
    @Test func tvOSSaveSequenceClearingOverrideWithoutMarkerLeavesMarkerNil() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)
        let playlist = "https://provider.example/playlist.m3u"
        let secretWithOverride = try #require(M3UCredentialPayload.secretData(
            playlistURL: playlist, epgOverrideURL: "https://provider.example/xmltv.php"
        ))

        let id = try await service.addSource(kind: .m3uURL, displayName: "Quelle", secret: secretWithOverride)
        var snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt == nil)
        let credentialRef = try #require(snapshot.credentialRef)

        let clearedSecret = try #require(
            M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: "")
        )
        try service.updateSecret(credentialRef: credentialRef, secret: clearedSecret)

        #expect(store.value(for: credentialRef) == Data(playlist.utf8))
        snapshot = try #require(try await repository.source(id: id))
        #expect(snapshot.epgOverrideSetAt == nil)
    }
}
