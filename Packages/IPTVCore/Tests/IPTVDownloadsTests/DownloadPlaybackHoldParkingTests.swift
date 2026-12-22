import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-967 (Variante b): Jede Ablehnung eines Starts wegen eigener Wiedergabe parkt den Versuch
/// samt Kennung und Fortsetzungsblock in `suspended(.ownPlayback)` — unabhängig davon, ob die
/// Sperre bedingt, bereits eingerastet oder ungebunden ist.
///
/// **Namensliste dieser Datei:**
/// 1. `aResumeStartRefusedByAnUnconditionalHoldParksAndKeepsItsResumeBlock`
/// 2. `aResumeStartRefusedByALatchedHoldParksAndKeepsItsResumeBlock`
/// 3. `aResumeStartRefusedByOwnPlaybackAndRemoteOccupancyStillParks`
/// 4. `aResumeStartRefusedOnlyByRemoteOccupancyDoesNotPark`
/// 5. `aFailedParkUnderUnconditionalHoldIsRecoveredByReconcile`
extension DownloadPlaybackHoldTests {

    /// Bringt eine laufende, fortsetzbare Zeile durch eine erste Pause und deren Freigabe in den
    /// Fortsetz-Start und hält diesen am Resolver-Tor an.
    private func holdResumeStartAtResolver(
        _ fixture: Running
    ) async throws -> (gate: TestSignal, ending: Task<Void, Never>) {
        let harness = fixture.harness
        await harness.transport.setResumable(fixture.attempt)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID))
        await waitUntil("Zeile wartet nach erster Pause") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let callsBefore = await harness.resolver.callCount
        let ending = Task { await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Fortsetz-Start hängt am Resolver") {
            await harness.resolver.callCount > callsBefore
        }
        return (gate, ending)
    }

    /// **B967-1:** Eine vorbehaltlose (ungebundene) eigene Sperre lehnt einen Fortsetz-Start an der
    /// letzten Prüfung ab: Die Zeile parkt in `suspended(.ownPlayback)`, der Fortsetzungsblock
    /// bleibt erhalten und wird nach Ende der Sperre mit derselben Kennung fortgesetzt.
    @Test(.timeLimit(.minutes(1)))
    func aResumeStartRefusedByAnUnconditionalHoldParksAndKeepsItsResumeBlock() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await holdResumeStartAtResolver(fixture)

        #expect(
            await harness.coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: .unconditional
            )
        )
        await gate.open()
        await ending.value

        await waitUntil("Fortsetz-Start ist geparkt") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let parked = try #require(try await harness.snapshot(fixture.row.id))
        #expect(parked.suspensionReason == .ownPlayback)
        #expect(parked.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.transport.discardedResumeData.isEmpty)

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Zeile setzt mit dem Block fort") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(fixture.row.id)?.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    /// **B967-2:** Eine gebundene Sperre, die bereits eingerastet ist und danach widerrufen wird
    /// (der verworfene Start aus B-967), parkt einen in diesem Fenster ankommenden Fortsetz-Start
    /// ebenfalls — der Block geht nicht verloren.
    @Test(.timeLimit(.minutes(1)))
    func aResumeStartRefusedByALatchedHoldParksAndKeepsItsResumeBlock() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await holdResumeStartAtResolver(fixture)

        let source = PlaybackStartPermitSource()
        #expect(
            await harness.coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: source.permit()
            )
        )
        #expect(await harness.coordinator.conditionalHolds.isEmpty, "Sperre ist eingerastet.")
        source.revoke()

        await gate.open()
        await ending.value

        await waitUntil("Fortsetz-Start ist trotz eingerasteter Sperre geparkt") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let parked = try #require(try await harness.snapshot(fixture.row.id))
        #expect(parked.suspensionReason == .ownPlayback)
        #expect(parked.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.transport.discardedResumeData.isEmpty)

        // Freigabepunkt des verworfenen Starts gibt die eingerastete Sperre zurück.
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Zeile setzt mit demselben Block fort") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    /// **B967-3:** Bestehen eigene Wiedergabe und Fremdbelegung gleichzeitig, hat die eigene
    /// Wiedergabe Vorrang: Der Fortsetz-Start parkt mit `.ownPlayback` und behält seinen Block.
    @Test(.timeLimit(.minutes(1)))
    func aResumeStartRefusedByOwnPlaybackAndRemoteOccupancyStillParks() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await holdResumeStartAtResolver(fixture)

        let now = Date()
        let occupant = RemoteAccountOccupant(
            account: fixture.sourceID.uuidString, kind: .playback,
            deviceID: "apple-tv", deviceName: "Apple TV",
            startedAt: now, expiresAt: now.addingTimeInterval(60)
        )
        await harness.coordinator.remoteOccupancyChanged(
            RemoteOccupancySnapshot(
                ownDeviceID: "iphone", occupants: [occupant], observedAt: now, revision: 1
            )
        )
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID))

        await gate.open()
        await ending.value

        await waitUntil("Fortsetz-Start ist trotz zusätzlicher Fremdbelegung geparkt") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let parked = try #require(try await harness.snapshot(fixture.row.id))
        #expect(parked.suspensionReason == .ownPlayback)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **B967-4:** Hält ausschließlich eine Fremdbelegung (keine eigene Wiedergabe) das Konto,
    /// bleibt es beim bisherigen Weg: Der Versuch wird zurückgegeben statt wegen eigener Wiedergabe
    /// zu parken.
    @Test(.timeLimit(.minutes(1)))
    func aResumeStartRefusedOnlyByRemoteOccupancyDoesNotPark() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await holdResumeStartAtResolver(fixture)

        let now = Date()
        let occupant = RemoteAccountOccupant(
            account: fixture.sourceID.uuidString, kind: .playback,
            deviceID: "apple-tv", deviceName: "Apple TV",
            startedAt: now, expiresAt: now.addingTimeInterval(60)
        )
        await harness.coordinator.remoteOccupancyChanged(
            RemoteOccupancySnapshot(
                ownDeviceID: "iphone", occupants: [occupant], observedAt: now, revision: 1
            )
        )

        await gate.open()
        await ending.value

        await waitUntil("Ohne eigene Wiedergabe landet die Zeile in queued") {
            (try? await harness.snapshot(fixture.row.id))?.status == .queued
        }
        #expect(await harness.transport.discardedResumeData == [fixture.attempt])
    }

    /// **B967-5:** Scheitert das Speichern des Parkens unter einer ungebundenen Sperre, bleibt der
    /// Block über `unsavedParks` erhalten und der nächste Abgleich holt `.suspended(.ownPlayback)`
    /// mit derselben Kennung nach.
    @Test(.timeLimit(.minutes(1)))
    func aFailedParkUnderUnconditionalHoldIsRecoveredByReconcile() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await holdResumeStartAtResolver(fixture)

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID))
        await harness.registry.failNextApplies(3)

        await gate.open()
        await ending.value

        #expect(try await harness.snapshot(fixture.row.id)?.status == .preparing)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.coordinator.unsavedParks.contains(fixture.attempt))

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        let rerun = Task { await harness.coordinator.run() }
        defer { rerun.cancel() }
        await waitUntil("Nach Erholung setzt die Zeile mit demselben Block fort") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(fixture.row.id)?.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
        #expect(await harness.transport.discardedResumeData.isEmpty)
        #expect(await harness.coordinator.unsavedParks.isEmpty)
    }
}
