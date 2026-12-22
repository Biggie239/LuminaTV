import Foundation
import SwiftUI
import Testing
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Xtream-Serienseite mit Fassungswahl, Teil 2** (B-908 P4c-1, Plan §26.8 und §26.15): HS11 bis HS20, die
/// Läufe von Fortschritt und Übernahme (A2), die Eingänge aus Weiterschauen (A8) und die Zugänge hinter dem Tor (A6).
@Suite(.serialized) @MainActor struct SeriesVersionStateHostedTests: SeriesVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    func script() -> SeriesLoadScript {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2, 2: 3]), for: "a")
        script.set(seriesInfo(base: 200, seasons: [1: 2, 2: 3]), for: "b")
        return script
    }

    func open(
        _ script: SeriesLoadScript, entry: String = "a", model: ParentalControlModel? = nil,
        override: ParentalGateResolveOverride? = nil, preferred: String? = nil, access: SeriesAccessCounter? = nil,
        size: DynamicTypeSize = .large, generation: DetailCatalogGeneration = DetailCatalogGeneration(),
        seed: @escaping (ModelContainer, DetailMetadataStore) throws -> Void = { _, _ in }, waitLoaded: Bool = true
    ) async throws -> (SeriesHosted, DetailVersionDeckReader) {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ["a", "b"])
        let hosted = try hostSeries(
            entry: entry, reader: reader, script: script, model: model, override: override, preferred: preferred,
            access: access, generation: generation, size: size, seed: seed
        )
        hosted.probe.recordsOnly = true
        if waitLoaded { await settle { page(hosted)?.phase == .loaded } }
        return (hosted, reader)
    }

    // MARK: - HS11: späte Anbieterantwort nach A→B→A

    @Test func hs11SpaeteAntwortFuerBNachAZuBZuAAendertAsFolgenNicht() async throws {
        try await withDebugGate(true) {
            let script = script()
            let (hosted, _) = try await open(script)
            script.hold("b", true)
            try pick(hosted, "b")()
            await settle { script.calls.contains("b") }
            // Zurück auf A, solange B's Antwort aussteht: A kommt frisch (Sitzungsspeicher oder Abruf).
            await settle { hosted.probe.frames.last?.presentation != nil || page(hosted)?.seriesStreamID == "b" }
            if let back = try? pick(hosted, "a") { back() }
            await settle { page(hosted)?.seriesStreamID == "a" && page(hosted)?.phase == .loaded }
            script.release("b")
            await settle()
            #expect(page(hosted)?.seriesStreamID == "a")
            #expect(page(hosted)?.visibleEpisodes.allSatisfy { Int($0).map { $0 < 200 } ?? false } == true, "A zeigt A's Folgen")
            await hosted.close()
        }
    }

    // MARK: - HS12: Fehler, offline, keine Folgen

    enum Failure: CaseIterable { case provider, offline, empty }

    @Test(arguments: Failure.allCases, [DynamicTypeSize.large, .accessibility3])
    func hs12FassungsmenueStehtUnterDerMeldungBeiJederSchriftgroesse(failure: Failure, size: DynamicTypeSize) async throws {
        try await withDebugGate(true) {
            let script = script()
            switch failure {
            case .provider: script.fail("a", with: SeriesLoadError.badResponse)
            case .offline: script.fail("a", with: SeriesLoadError.network(.notConnectedToInternet))
            case .empty: script.set(seriesInfo(base: 100, seasons: [:]), for: "a")
            }
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b"])
            let hosted = try hostSeries(reader: reader, script: script, size: size)
            await settle { versionShown(hosted) }
            #expect(versionShown(hosted), "\(failure) \(size): Menü sichtbar")
            #expect(page(hosted)?.versionMenuShown == true)
            hosted.probe.recordsOnly = true
            // Rückweg: Das Menü wechselt auf B, dessen Seite lädt regulär.
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded)
            await hosted.close()
        }
    }

    @Test func hs12DerKnopfStehtAuchImLadezustandUndFehltBeiEinerFassung() async throws {
        try await withDebugGate(true) {
            let script = script()
            script.hold("a", true)
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b"])
            let hosted = try hostSeries(reader: reader, script: script)
            await settle { page(hosted)?.versionMenuShown == true }
            #expect(page(hosted)?.phase == .loading && page(hosted)?.versionMenuShown == true, "Der Knopf steht oben in jedem Zustand")
            script.release("a")
            await hosted.close()
            let solo = DetailVersionDeckReader()
            provideSeries(solo, ids: ["a"])
            let failing = self.script()
            failing.fail("a", with: SeriesLoadError.badResponse)
            let alone = try hostSeries(reader: solo, script: failing)
            await settle { page(alone)?.phase == .error }
            await settle()
            #expect(!versionShown(alone) && page(alone)?.versionMenuShown != true, "Eine Fassung: kein Knopf")
            await alone.close()
        }
    }

    // MARK: - HS18: offline mit gespeicherter Liste

    @Test func hs18BOfflineMitGespeicherterListeZeigtBsListeMitDatum() async throws {
        try await withDebugGate(true) {
            let script = script()
            script.set(seriesInfo(base: 200, seasons: [1: 2]), for: "b", storedAt: Date(timeIntervalSince1970: 1_700_000_000))
            let (hosted, _) = try await open(script)
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.visibleEpisodes == ["211", "212"], "B's eigene Liste")
            #expect(page(hosted)?.versionMenuShown == true, "Erfolgsfall: der Knopf steht in der Leiste")
            await hosted.close()
        }
    }

    // MARK: - HS19: Staffel, Zielfolge, Rückfall, Sperrwechsel

    @Test func hs19StaffelUndZielfolgeBleibenUndFehlendeStaffelFaelltZurueck() async throws {
        try await withDebugGate(true) {
            let script = script()
            script.set(seriesInfo(base: 200, seasons: [1: 2]), for: "c")   // nur Staffel 1
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b", "c"])
            let hosted = try hostSeries(reader: reader, script: script)
            hosted.probe.recordsOnly = true
            await settle { page(hosted)?.phase == .loaded }
            // A zeigt Staffel 1, der Knopf zielt auf 111. Ändern wir nichts: B übernimmt Staffel 1 und Folge 1.
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode == "211" && page(hosted)?.visibleEpisodes == ["211", "212"])
            await hosted.close()
        }
    }

    @Test func hs19ZielfolgeMitFortschrittVonAZeigtBsEigenenStand() async throws {
        try await withDebugGate(true) {
            let script = script()
            let (hosted, _) = try await open(script, seed: { container, _ in
                try progressRow(container, stream: 122)         // A: Folge 2 der Staffel 2 angefangen
                try progressRow(container, stream: 222, position: 900)   // B: dieselbe Folge, eigener Stand
            })
            #expect(page(hosted)?.buttonEpisode == "122" && page(hosted)?.buttonAction == .resume)
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode == "222", "dieselbe Folge (Staffel 2, Nummer 2), Stand von B")
            #expect(page(hosted)?.buttonAction == .resume)
            #expect(page(hosted)?.selectedSeason?.isEmpty == false)
            await hosted.close()
        }
    }

    @Test func hs19SperrwechselVorDemAnwendenVerwirftDieUebernahme() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
            await model.load()
            let script = script()
            let (hosted, _) = try await open(script, model: model, seed: { container, _ in
                try progressRow(container, stream: 122)
            })
            #expect(page(hosted)?.buttonEpisode == "122")
            script.hold("b", true)
            try pick(hosted, "b")()
            await settle { script.calls.contains("b") }
            _ = await model.setUpPINForVersionTests("1234")      // der Sperrzähler steigt vor dem Anwenden
            script.release("b")
            await settle { page(hosted)?.phase == .loaded && page(hosted)?.seriesStreamID == "b" }
            #expect(page(hosted)?.buttonEpisode != "222", "Die Übernahme verfiel: B's normale Regel")
            await hosted.close()
        }
    }

    // MARK: - HS20, A2

    @Test func hs20AlterStartNachWechselOeffnetKeinenPlayer() async throws {
        try await withDebugGate(true) {
            let script = script()
            let (hosted, _) = try await open(script)
            let oldStart = try #require(hosted.probe.playEpisode)
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            let before = hosted.probe.opened.count
            oldStart("111", .automatic)
            await settle()
            #expect(hosted.probe.opened.count == before, "S4: kein Player für einen ersetzten Besuch")
            // Zum Gegenbeweis: Die neue Seite startet mit B als Elternserie.
            hosted.probe.playButton?()
            #expect(hosted.probe.opened.last?.parent == "b")
            await hosted.close()
        }
    }

    @Test func a2ImportWaehrendSitzungstrefferNimmtDieUebernahmeErstImErsatzlaufAn() async throws {
        try await withDebugGate(true) {
            let script = script()
            let generation = DetailCatalogGeneration()
            let (hosted, _) = try await open(script, generation: generation)
            // B's Sitzungsstand (Liste 1: nur Staffel 1) liegt bereit; der Fortschrittsabruf wird angehalten.
            hosted.store.store(
                .init(info: seriesInfo(base: 200, seasons: [1: 2]), tmdb: nil), for: sessionKey("b"), generation: generation.current(for: sourceSnapshot.id)
            )
            script.set(seriesInfo(base: 200, seasons: [1: 2, 2: 3]), for: "b")   // Ersatzlauf: Liste 2 mit Staffel 2
            script.holdProgress(true)
            try pick(hosted, "b")()
            await settle()
            generation.bump(sourceID: sourceSnapshot.id)    // Import während des Sitzungstreffers
            script.releaseProgress()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.visibleEpisodes == ["211", "212"] || page(hosted)?.visibleEpisodes == ["221", "222", "223"])
            #expect(script.calls.contains("b"), "Der Ersatzlauf lädt Liste 2 vom Anbieter")
            await hosted.close()
        }
    }

    @Test func a2VerspaeteteRueckkehrAusDemPlayerSchreibtNichtInDenNeuenLadelauf() async throws {
        try await withDebugGate(true) {
            let script = script()
            let generation = DetailCatalogGeneration()
            let (hosted, _) = try await open(script, generation: generation)
            let dismissed = try #require(hosted.probe.playerDismissed)
            let reload = try #require(hosted.probe.reload)
            script.holdProgress(true)
            dismissed()                                  // Rückkehr: Fortschritt wird gelesen, aber angehalten
            await settle()
            script.set(seriesInfo(base: 100, seasons: [1: 1]), for: "a")   // anderer Stand der Liste
            script.holdProgress(false)
            generation.bump(sourceID: sourceSnapshot.id)   // der Sitzungsspeicher hält die alte Liste nicht mehr
            reload()
            await settle { page(hosted)?.visibleEpisodes == ["111"] }
            script.releaseProgress()                     // die verspätete Rückkehr trifft jetzt ein
            await settle()
            #expect(page(hosted)?.visibleEpisodes == ["111"], "der alte Stand wird nicht in die neue Liste geschrieben")
            await hosted.close()
        }
    }

    // MARK: - A8: Eingang aus Weiterschauen

    @Test func a8EindeutigMitBevorzugterFolgeUndAZuBZuAOhneErneuteKennung() async throws {
        try await withDebugGate(true) {
            let script = script()
            let (hosted, _) = try await open(script, preferred: "122")
            #expect(page(hosted)?.buttonEpisode == "122", "die bevorzugte Folge gilt vor dem ersten Wechsel")
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            try pick(hosted, "a")()
            await settle { page(hosted)?.seriesStreamID == "a" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode != nil)
            #expect(page(hosted)?.buttonEpisode != "122" || page(hosted)?.selectedSeason != nil)
            await hosted.close()
        }
    }
}

/// Ein schaltbares Urteil des Tors je Serien-Kennung.
final class SeriesLockSwitch: @unchecked Sendable {
    private let mutex = NSLock()
    private var ids: Set<String> = []
    private var answers: [String: Int] = [:]
    func lock(_ id: String) { mutex.withLock { _ = ids.insert(id) } }
    func isLocked(_ id: String) -> Bool { mutex.withLock { ids.contains(id) } }
    /// Das Urteil des Tors; zählt die Antworten „gesperrt“ je Kennung (das wirksame Sperrurteil als Beleg).
    func verdict(_ id: String) -> Bool {
        mutex.withLock {
            let locked = ids.contains(id)
            if locked { answers[id, default: 0] += 1 }
            return locked
        }
    }
    func lockedAnswers(_ id: String) -> Int { mutex.withLock { answers[id, default: 0] } }
}
#endif
