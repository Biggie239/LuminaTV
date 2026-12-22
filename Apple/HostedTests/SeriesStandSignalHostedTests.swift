import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Listengeneration, Signal und Sichtbilder der Xtream-Seite** (B-908 P5d-4, Plan §29.29.4):
/// ES-H12a [X], ES-H12b [X], ES-H12c [X], ES-H12d [X], ES-H12e [X], ES-HS [X].
@Suite(.serialized)
@MainActor
struct SeriesStandSignalHostedTests: SeriesStandWorld {
    let sourceSnapshot = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Prüf-Xtream", credentialRef: nil, createdAt: Date())

    /// **ES-H12a [X]:** Zwei Szenen auf demselben Speicher, **kein künstliches Neuzeichnen**:
    /// Seite A ruht mit sichtbarem Stand aus Fassung B. Seite B lädt Fassung B über den echten `CachedSeriesEpisodeLoader`
    /// und speichert eine widersprechende Folgenliste (andere Folgennummer für dieselbe Stream-ID). Seite A fällt von
    /// selbst auf den eigenen Stand und liest neu.
    @Test func esH12aZweiSzenenEchterLaderKeinKuenstlichesNeuzeichnen() async throws {
        try await withDebugGate(true) {
            // Numerische Serien-Kennungen, weil `SeriesEpisodeLoader.loadSeriesInfo` `Int(seriesID)` verlangt.
            let rigA = try await standRig(
                entry: "100", rows: [.init(version: "200", number: 1, position: 0, finished: true)],
                versions: ["100", "200"]
            )
            let stream1 = episodeStreamID("100", 1, 1)
            #expect(finishedShown(rigA, stream1) == true)
            let readsBefore = rigA.recorder.reads

            // Seite B teilt denselben Container und lädt Fassung 200 über den echten `CachedSeriesEpisodeLoader`,
            // dessen Transport eine widersprechende Liste liefert (Folge 1 von 200 steht dort als Staffel 1, Folge 9).
            let credentialRef = UUID()
            let credentials = SeriesMDBListKeychain()
            try credentials.save(
                credentialRef: credentialRef,
                secret: XtreamCredentialPayload(host: "p.example", port: 80, username: "u", password: "p", https: false).encoded()
            )
            let foreignEpisodeID = episodeStreamID("200", 1, 1)
            let contradictingPayload = Data(
                """
                {"info":{"name":"Serie 200"},"episodes":{"1":[{"id":"\(foreignEpisodeID)",\
                "episode_num":9,"title":"Folge 9","container_extension":"mp4","season":1}]}}
                """.utf8
            )
            let rigB = try await standRig(
                entry: "200", rows: [], versions: ["100", "200"], waitsForRead: false,
                existingContainer: rigA.hosted.container, skipSeed: true
            )
            await settleLong { rigB.probe.reload != nil && page(rigB.hosted)?.phase == .loaded }
            let loader = CachedSeriesEpisodeLoader(
                base: SeriesEpisodeLoader(
                    transport: HTTPTransport { _ in contradictingPayload },
                    store: credentials
                ),
                cache: .make(modelContainer: rigA.hosted.container)
            )
            let sourceWithCred = SourceSnapshot(
                id: sourceSnapshot.id, kind: .xtream, displayName: sourceSnapshot.displayName,
                credentialRef: credentialRef, createdAt: sourceSnapshot.createdAt
            )
            rigB.script.override("200") { id, _, _ in
                try await loader.loadSeriesInfo(seriesID: id, source: sourceWithCred)
            }
            // Sitzungsspeicher von B entwerten, damit `reload` den echten `CachedSeriesEpisodeLoader` ausführt.
            rigB.hosted.generation.bump(sourceID: sourceSnapshot.id)
            let reload = try #require(rigB.probe.reload)
            reload()

            // Seite A zeichnet sich über `SeriesEpisodeListSignal` von selbst neu, fällt auf den eigenen Stand zurück
            // und liest neu — ohne dass der Test auf Seite A irgendeinen Auslöser aufruft.
            await settleLong { rigA.recorder.reads > readsBefore && finishedShown(rigA, stream1) == nil }
            #expect(rigA.recorder.reads > readsBefore)
            #expect(finishedShown(rigA, stream1) == nil)
        }
    }

    /// **ES-H12b [X]:** Speichern während der Lesung, später Erfolg: das Ergebnis wird verworfen, genau eine Wiederholung.
    @Test func esH12bSpeichernWaehrendDerLesungVerworfenGenauEineWiederholung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            // Während der ersten Lesung speichert eine andere Szene eine Liste → Listengeneration steigt.
            let cache = SeriesEpisodeListCache.make(modelContainer: rig.hosted.container)
            try await cache.store(seriesInfo(base: 2_000, seasons: [1: 3]), sourceID: sourceSnapshot.id, seriesID: "b")
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.contains(false))
            #expect(rig.recorder.finishOutcomes.contains(true))
            #expect(rig.recorder.reads == 2)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
        }
    }

    /// **ES-H12c [X]:** Speichern während der Lesung mit spätem Fehler: nichts geschrieben, eigener Stand.
    @Test func esH12cSpeichernWaehrendDerLesungMitSpaetemFehlerNichtsGeschrieben() async throws {
        try await withDebugGate(true) {
            let latch = StandReaderLatch(readings: [:], fallback: nil)
            let rig = try await standRig(rows: [], waitsForRead: false, reader: latch.read)
            await settleLong { latch.callCount == 1 }
            let cache = SeriesEpisodeListCache.make(modelContainer: rig.hosted.container)
            try await cache.store(seriesInfo(base: 2_000, seasons: [1: 3]), sourceID: sourceSnapshot.id, seriesID: "b")
            latch.release(1)
            await settleLong { latch.callCount >= 2 }
            latch.release(2)
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.overlayBuilds == 0)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
        }
    }

    /// **ES-H12d [X]:** Verdrängung einer Liste (Speichern einer dritten Serie stößt Signal & Listengeneration an):
    /// Seite A zeichnet neu und liest neu.
    @Test func esH12dVerdraengungEinerListeSeiteAZeichnetNeuUndLiestNeu() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let cache = SeriesEpisodeListCache.make(modelContainer: rig.hosted.container)
            let readsBefore = rig.recorder.reads
            try await cache.store(seriesInfo(base: 9_000, seasons: [1: 2]), sourceID: sourceSnapshot.id, seriesID: "other-3")
            await settleLong { rig.recorder.reads > readsBefore && rig.recorder.finishes >= 2 }
            #expect(rig.recorder.reads > readsBefore)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
        }
    }

    /// **ES-H12e [X]:** Zweiter Wechsel während der Wiederholung: keine dritte Runde in der Schleife; der Task liest
    /// unter dem neuen Schlüssel.
    @Test func esH12eZweiterWechselWaehrendDerWiederholungTaskLiestUnterNeuemSchluessel() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)],
                waitsForRead: false, holds: [.afterReader, .beforeRetry]
            )
            let cache = SeriesEpisodeListCache.make(modelContainer: rig.hosted.container)
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            // Erster Wechsel während Versuch 0 → Ablehnung → Schleife geht zu Versuch 1 (`beforeRetry`).
            try await cache.store(seriesInfo(base: 2_000, seasons: [1: 3]), sourceID: sourceSnapshot.id, seriesID: "b")
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.gate(.beforeRetry).heldCount == 1 }
            rig.recorder.gate(.afterReader).holds = true
            rig.recorder.gate(.beforeRetry).release()
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            // Zweiter Wechsel während Versuch 1 (Wiederholung) → Versuch 1 wird abgelehnt, Schleife endet ohne 3. Runde;
            // danach startet SwiftUI den Task unter dem neuen Schlüssel.
            try await cache.store(seriesInfo(base: 2_000, seasons: [1: 3]), sourceID: sourceSnapshot.id, seriesID: "b")
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 3 && rig.recorder.finishOutcomes.last == true }
            #expect(rig.recorder.finishOutcomes.prefix(2) == [false, false])
            #expect(rig.recorder.finishOutcomes.last == true)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
        }
    }

    /// **ES-HS [X]:** Sichtbild für die Abnahme (nur wenn `ESHS_RESULT_DIR` gesetzt ist): Folge 1 „Gesehen“ und Folge 2
    /// mit Fortschrittsbalken und „Fortsetzen“.
    @Test func esHSBilderGesehenUndTeilstandMitBalken() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [
                    .init(number: 1, position: 0, finished: true, updated: 100),
                    .init(number: 2, position: 900, duration: 1_800, finished: false, updated: 200)
                ],
                frameHeight: 1_400
            )
            let stream1 = episodeStreamID("a", 1, 1)
            let stream2 = episodeStreamID("a", 1, 2)
            #expect(finishedShown(rig, stream1) == true)
            #expect(positionShown(rig, stream2) == 900)
            #expect(button(rig) == stream2)
            await standShot(rig, name: "p5d4-xtream-folgenstand")
        }
    }
}
#endif
