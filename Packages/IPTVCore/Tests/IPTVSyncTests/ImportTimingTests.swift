import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-788 — der Messzähler des Imports und seine Protokollzeile.
///
/// Diese Suite deckt bewusst auch die Fehler- und Abbruchausgänge ab: Eine Messung, die nur
/// gelingt, wenn alles gelingt, verschweigt genau die Läufe, wegen derer gemessen wird.
@Suite struct ImportTimingTests {
    private let quelle = UUID()

    private func makeSnapshot(kind: SourceKind = .m3uURL, credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: kind, displayName: "Messquelle",
            credentialRef: credentialRef, createdAt: Date()
        )
    }

    // MARK: - Zähler

    @Test func mehrfacheBeitraegeDerselbenPhaseAddierenSich() {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .xtream)
        zaehler.add(stage: .channels, phase: .holen, duration: .milliseconds(120))
        zaehler.add(stage: .channels, phase: .holen, duration: .milliseconds(80))

        let bericht = zaehler.report(outcome: .ok)
        let holen = bericht.entries.first { $0.stage == .channels && $0.phase == .holen }

        // Der Xtream-Weg holt je Stufe Kategorien UND Streams. Die Frage lautet „wie viel Zeit
        // ging in dieser Stufe ins Netz", nicht „wie lang war die längste Einzelanfrage".
        #expect(holen?.milliseconds == 200)
    }

    @Test func derEmpfaengerBuchtAufDieGebundeneStufe() {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .xtream)
        let empfaenger = zaehler.sink(for: .series)
        empfaenger(.holen, .milliseconds(50))
        empfaenger(.lesen, .milliseconds(30))

        let bericht = zaehler.report(outcome: .ok)

        #expect(bericht.entries.allSatisfy { $0.stage == .series })
        #expect(bericht.entries.count == 2)
    }

    @Test func gemesseneDauerZaehltAuchWennDerAbschnittWirft() async {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .m3u)
        struct Netzfehler: Error {}

        _ = try? await zaehler.measure(stage: .channels, phase: .holen) {
            try await Task.sleep(for: .milliseconds(5))
            throw Netzfehler()
        }

        let bericht = zaehler.report(outcome: .fehler)
        // Ein Abruf, der nach langer Wartezeit scheitert, hat genau diese Wartezeit gekostet.
        #expect(bericht.entries.contains { $0.stage == .channels && $0.phase == .holen })
    }

    // MARK: - Protokollzeile

    private func beispielbericht(
        outcome: ImportTimingReport.Outcome = .ok
    ) -> ImportTimingReport {
        ImportTimingReport(
            sourceID: quelle, route: .m3u, outcome: outcome, totalMilliseconds: 4200,
            entries: [
                .init(stage: .epg, phase: .holen, milliseconds: 900),
                .init(stage: .channels, phase: .holen, milliseconds: 1500),
                .init(stage: .channels, phase: .schreiben, milliseconds: 1800),
            ],
            counts: [.channels: 15_234, .epg: 88_000]
        )
    }

    @Test func dieZeileNenntDieStufenInLaufreihenfolge() throws {
        let zeile = beispielbericht().logMessage
        let livePos = try #require(zeile.range(of: "live.holenMs="))
        let epgPos = try #require(zeile.range(of: "epg.holenMs="))

        #expect(zeile.hasPrefix("import-timing "))
        #expect(zeile.contains("weg=m3u"))
        #expect(zeile.contains("gesamtMs=4200"))
        #expect(zeile.contains("live.n=15234"))
        // Live steht vor EPG, obwohl der EPG-Eintrag im Bericht zuerst kam: Die Zeile ordnet nach
        // dem Ablauf, nicht nach der Reihenfolge des Eintragens.
        #expect(livePos.lowerBound < epgPos.lowerBound)
    }

    @Test func nichtGemessenePhasenFehlenStattAlsNullZuErscheinen() {
        let zeile = beispielbericht().logMessage

        // `lesen` wurde nicht gemessen. Als `0` gemeldet behauptete die Zeile, das Zerlegen habe
        // keine Zeit gekostet — während es in Wahrheit gar nicht stattgefunden hat.
        #expect(!zeile.contains("live.lesenMs="))
        #expect(!zeile.contains("live.anmeldenMs="))
    }

    /// **Jeder Schlüssel genau einmal**. Ein doppelt vorkommender Schlüssel
    /// wäre in einem `schlüssel=wert`-Format mehrdeutig — ein Auswerter müsste willkürlich
    /// „erster", „letzter" oder „beide" wählen, und die Messreihe hinge an dieser Willkür.
    /// Geprüft wird die ganze Zeile, nicht nur `gesamtMs`: Eine Prüfung auf einen einzelnen
    /// Schlüssel ginge glatt durch, wenn ein anderer doppelt erschiene.
    @Test func jederSchluesselStehtGenauEinmalInDerZeile() throws {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .xtream)
        for stufe in ImportStage.allCases {
            for phase in ImportTimingPhase.allCases {
                zaehler.add(stage: stufe, phase: phase, duration: .milliseconds(3))
            }
            zaehler.note(stage: stufe, count: 11)
        }

        let felder = zaehler.report(outcome: .ok).logMessage.split(separator: " ").dropFirst()
        let schluessel = felder.map { $0.prefix(while: { $0 != "=" }) }

        #expect(schluessel.count == Set(schluessel).count)
        #expect(schluessel.filter { $0 == "gesamtMs" }.count == 1)
        // Jedes Feld ist wirklich ein Paar — ein Feld ohne `=` waere ein stiller Formatbruch.
        #expect(felder.allSatisfy { $0.contains("=") })
    }

    /// ADR 0002 als **Negativliste**: geprüft wird, was nicht in der Zeile stehen darf. Eine
    /// Positivliste („enthält Stufe X") ginge glatt durch, wenn versehentlich eine Adresse
    /// danebenstünde.
    @Test func dieZeileTraegtWederAdresseNochZugangsdaten() {
        let zeile = beispielbericht().logMessage.lowercased()

        for verboten in ["http", "://", "@", "user", "pass", "token", "secret", ".m3u", "xmltv"] {
            #expect(!zeile.contains(verboten), "Messzeile enthält \(verboten)")
        }
    }

    @Test(arguments: [
        ImportTimingReport.Outcome.ok, .fehler, .abbruch,
    ])
    func jederAusgangErscheintInDerZeile(_ outcome: ImportTimingReport.Outcome) {
        #expect(beispielbericht(outcome: outcome).logMessage.contains("ergebnis=\(outcome.rawValue)"))
    }

    // MARK: - Vollständigkeit des Vokabulars

    /// Verhindert die stille Lücke: Eine später ergänzte Import-Stufe, die niemand in
    /// `timingOrder` einträgt, fiele aus jeder Messzeile — ohne dass irgendetwas rot würde.
    @Test func jedeImportStufeStehtInDerMessreihenfolge() {
        #expect(Set(ImportStage.timingOrder) == Set(ImportStage.allCases))
        #expect(ImportStage.timingOrder.count == ImportStage.allCases.count)
    }

    @Test func jedeStufeHatEinenEindeutigenKurznamen() {
        let namen = ImportStage.allCases.map(\.timingName)
        #expect(Set(namen).count == namen.count)
        #expect(namen.allSatisfy { !$0.isEmpty })
    }

    /// Das Eingabe-Alphabet der Phasen, nicht eine Stichprobe: Jede Phase muss mit ihrem eigenen
    /// Namen in der Zeile landen, sonst verschwänden zwei Phasen unter einer Zahl.
    @Test func jedePhaseErscheintMitEigenemNamen() {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .xtream)
        for phase in ImportTimingPhase.allCases {
            zaehler.add(stage: .channels, phase: phase, duration: .milliseconds(7))
        }
        let zeile = zaehler.report(outcome: .ok).logMessage

        for phase in ImportTimingPhase.allCases {
            #expect(zeile.contains("live.\(phase.rawValue)Ms=7"), "Phase \(phase.rawValue) fehlt")
        }
        #expect(Set(ImportTimingPhase.allCases.map(\.rawValue)).count == ImportTimingPhase.allCases.count)
    }

    @Test func jederQuellenTypBekommtEinenEigenenWeg() {
        let wege = SourceKind.allCases.map { ImportTimingRoute($0) }
        #expect(Set(wege.map(\.rawValue)).count == SourceKind.allCases.count)
    }

    // MARK: - Ausgang eines Laufs

    @Test func einAbbruchWirdNichtAlsFehlerGebucht() {
        // In denselben Topf geworfen ließe ein Abbruch später niemanden mehr erkennen, dass der
        // Nutzer selbst gestoppt hat — und seine Dauer verzerrte jede Auswertung.
        #expect(SourceImporter.timingOutcome(for: CancellationError()) == .abbruch)
        #expect(SourceImporter.timingOutcome(for: ImportError.network(nil)) == .fehler)
        #expect(SourceImporter.timingOutcome(for: ImportError.sourceRemoved) == .fehler)
    }

    // MARK: - Am echten Importweg

    @Test func m3uImportMisstAlleVierPhasenDerLiveStufe() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="DE",Das Erste
        http://host/stream/1.ts
        """
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )
        let zaehler = ImportTimingRecorder(sourceID: source.id, route: .m3u)

        _ = try await importer.import(source, timing: zaehler)

        // Gelesen wird der Bericht, den der Import SELBST gemeldet hat — nicht einer, den der
        // Test hinterher erzeugt. Sonst belegte er die Meldestelle gar nicht.
        let bericht = try #require(zaehler.reportedReport)
        #expect(bericht.outcome == .ok)
        let liveP = Set(bericht.entries.filter { $0.stage == .channels }.map(\.phase))
        #expect(liveP == [.holen, .lesen, .umformen, .schreiben])
        #expect(bericht.counts[.channels] == 1)
        #expect(bericht.totalMilliseconds >= 0)
    }

    @Test func einGescheiterterM3UImportMisstDasHolenTrotzdem() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.timedOut) }, store: store, cache: cache
        )
        let zaehler = ImportTimingRecorder(sourceID: source.id, route: .m3u)

        await #expect(throws: ImportError.self) {
            _ = try await importer.import(source, timing: zaehler)
        }

        let bericht = try #require(zaehler.reportedReport)
        #expect(bericht.outcome == .fehler)
        // Genau dieser Fall ist der teure: Der Nutzer hat auf eine Zeitüberschreitung gewartet.
        #expect(bericht.entries.contains { $0.stage == .channels && $0.phase == .holen })
        #expect(!bericht.entries.contains { $0.phase == .schreiben })
    }

    /// **Der abgewiesene Start bekommt seine Zeile**. Läuft gerade ein Reset,
    /// wirft `ResetGate.allowOrThrow()` noch vor dem Öffnen des Importfensters. Vorher blieb
    /// genau dieser echte Fehlerpfad stumm, während die Zusage „genau eine Zeile je Lauf" lautete.
    @Test func einAbgewiesenerStartSchreibtTrotzdemGenauEinenBericht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data("#EXTM3U".utf8) }, store: store, cache: cache
        )
        let zaehler = ImportTimingRecorder(sourceID: source.id, route: .m3u)
        let sperre = ActivityQuiesce()
        sperre.engage()

        await ActivityQuiesce.$current.withValue(sperre) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await importer.import(source, timing: zaehler)
            }
        }

        let bericht = try #require(zaehler.reportedReport)
        #expect(bericht.outcome == .fehler)
        // Kein Import hat stattgefunden — also darf auch keine Stufe eine Dauer melden. Eine Zeile
        // mit erfundenen Phasenzahlen wäre schlimmer als gar keine.
        #expect(bericht.entries.isEmpty)
        #expect(bericht.counts.isEmpty)
    }

    /// Der Abbruchpfad **an der echten Meldestelle**, nicht nur an der Ausgangs-Zuordnung.
    /// Abgebrochen wird die Aufgabe des Imports, nicht die des Tests — sonst
    /// gäbe Swift Testing den Test selbst als übersprungen aus statt als bestanden.
    @Test func einAbbruchMeldetSichAnDerEchtenStelleAlsAbbruch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="DE",Das Erste
        http://host/stream/1.ts
        """
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )
        let zaehler = ImportTimingRecorder(sourceID: source.id, route: .m3u)

        let aufgabe = Task {
            try await importer.import(source, timing: zaehler) { ereignis in
                // Synchron aus der Import-Aufgabe heraus — `withUnsafeCurrentTask` trifft damit
                // genau sie. Der nächste Abbruch-Prüfpunkt wirft dann deterministisch.
                if case .stageCompleted(.channels, _) = ereignis {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        _ = try? await aufgabe.value

        let bericht = try #require(zaehler.reportedReport)
        #expect(bericht.outcome == .abbruch)
        // Was bis zum Abbruch geschafft war, steht trotzdem in der Zeile.
        #expect(bericht.counts[.channels] == 1)
    }

    /// **Genau eine Zeile je Lauf** — der Vertrag liegt inzwischen im Zähler und nicht mehr in
    /// der Disziplin der Aufrufer. Ein zweiter Abschluss liefert denselben Bericht zurück und
    /// schreibt nichts nach; sonst könnten sich zwei Ausgänge in einem Abbruchrennen überholen
    /// und der Lauf erschiene zweimal in der Messreihe.
    @Test func einZweiterAbschlussAendertNichtsUndMeldetNichtErneut() {
        let zaehler = ImportTimingRecorder(sourceID: quelle, route: .m3u)
        zaehler.note(stage: .channels, count: 5)

        let erster = zaehler.report(outcome: .ok)
        zaehler.note(stage: .epg, count: 999)
        let zweiter = zaehler.report(outcome: .fehler)

        #expect(zweiter == erster)
        #expect(zweiter.outcome == .ok)
        #expect(zweiter.counts[.epg] == nil)
        #expect(zaehler.reportedReport == erster)
    }
}
