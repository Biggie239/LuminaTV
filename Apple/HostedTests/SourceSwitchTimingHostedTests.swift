import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-788 PR 2 — die zweite Messklammer: von der Übernahme einer Quelle bis zur stehenden
/// Startseite.
///
/// Der Schwerpunkt liegt auf den **Ausgängen**. Der Wechselweg hat auffällig viele: Erfolg,
/// Fehlschlag, ein neuer Wechsel, ein dazwischenkommender Import, ein Reset. Genau dort entsteht
/// entweder eine doppelte oder gar keine Zeile — und beides würde die Messreihe still verfälschen.
@MainActor
@Suite struct SourceSwitchTimingHostedTests {
    private let quelle = UUID()

    // MARK: - Protokollzeile

    @Test func dieZeileNenntArtErgebnisUndDauern() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)
        zaehler.add(.kategorien, .milliseconds(400))
        zaehler.add(.bilder, .milliseconds(250))

        let zeile = zaehler.report(outcome: .fertig).logMessage

        #expect(zeile.hasPrefix("uebergabe-timing "))
        #expect(zeile.contains("art=quellenwechsel"))
        #expect(zeile.contains("ergebnis=fertig"))
        #expect(zeile.contains("kategorienMs=400"))
        #expect(zeile.contains("bilderMs=250"))
    }

    /// **Jeder Schlüssel genau einmal** — dieselbe Prüfung wie an der Importzeile (PR 1).
    /// Ein doppelter Schlüssel wäre in einem `schlüssel=wert`-Format mehrdeutig.
    @Test func jederSchluesselStehtGenauEinmalInDerZeile() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)
        for phase in SourceSwitchTimingPhase.allCases {
            zaehler.add(phase, .milliseconds(9))
        }

        let felder = zaehler.report(outcome: .fertig).logMessage.split(separator: " ").dropFirst()
        let schluessel = felder.map { $0.prefix(while: { $0 != "=" }) }

        #expect(schluessel.count == Set(schluessel).count)
        #expect(felder.allSatisfy { $0.contains("=") })
    }

    /// **Der Weg nach dem ersten Import kennt keine Stufen** — er wartet nur auf den
    /// Bildschirmaufbau. Eine Aufteilung zu melden, die es dort gar nicht gibt, wäre erfunden.
    @Test func nachEinemImportStehenKeinePhasenInDerZeile() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .nachImport)

        let zeile = zaehler.report(outcome: .fertig).logMessage

        #expect(zeile.contains("art=nachImport"))
        for phase in SourceSwitchTimingPhase.allCases {
            #expect(!zeile.contains("\(phase.rawValue)Ms="), "Phase \(phase.rawValue) erfunden")
        }
    }

    /// ADR 0002 als Negativliste: geprüft wird, was **nicht** in der Zeile stehen darf.
    @Test func dieZeileTraegtWederAdresseNochZugangsdaten() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)
        zaehler.add(.kategorien, .milliseconds(1))

        let zeile = zaehler.report(outcome: .fertig).logMessage.lowercased()

        for verboten in ["http", "://", "@", "user", "pass", "token", "secret", ".m3u", "xmltv"] {
            #expect(!zeile.contains(verboten), "Übergabezeile enthält \(verboten)")
        }
    }

    // MARK: - Ausgänge

    @Test(arguments: [
        SourceSwitchTimingOutcome.fertig, .abgebrochen, .fehlgeschlagen,
    ])
    func jederAusgangErscheintInDerZeile(_ outcome: SourceSwitchTimingOutcome) {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)

        #expect(zaehler.report(outcome: outcome).logMessage.contains("ergebnis=\(outcome.rawValue)"))
    }

    /// **Genau eine Zeile je Übergabe.** Der Vertrag liegt im Zähler, nicht in der Disziplin der
    /// vielen Ausgänge — dieselbe Lehre wie an der Importmessung (PR 1).
    @Test func einZweiterAbschlussAendertNichts() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)
        zaehler.add(.kategorien, .milliseconds(30))

        let erster = zaehler.report(outcome: .fertig)
        zaehler.add(.bilder, .milliseconds(500))
        let zweiter = zaehler.report(outcome: .abgebrochen)

        #expect(zweiter == erster)
        #expect(zweiter.outcome == .fertig)
        #expect(zweiter.phases[.bilder] == nil)
    }

    /// **Der spezifischere Ausgang gewinnt, weil er zuerst kommt.** So funktioniert die Trennung
    /// von `fehlgeschlagen` und `abgebrochen` im Koordinator: `fail` meldet vor dem gemeinsamen
    /// Abräumweg, und der findet den Lauf dann bereits gemeldet vor.
    @Test func einFehlschlagWirdNichtNachtraeglichZumAbbruch() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)

        zaehler.report(outcome: .fehlgeschlagen)
        zaehler.report(outcome: .abgebrochen)

        #expect(zaehler.reportedReport?.outcome == .fehlgeschlagen)
    }

    // MARK: - Zuordnung

    /// Ein Bildschirmaufbau für eine **andere** Quelle darf die laufende Übergabe nicht beenden.
    /// Ohne diese Prüfung meldete der erste Neuaufbau irgendeiner Szene die Übergabe als fertig.
    @Test func einAufbauFuerEineFremdeQuelleBeendetDieUebergabeNicht() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .nachImport)

        #expect(zaehler.belongs(to: quelle))
        #expect(!zaehler.belongs(to: UUID()))
    }

    /// Mehrfache Beiträge derselben Phase addieren sich: Die Kategorienstufe startet sich selbst
    /// neu, wenn sich der Katalog mitten im Lauf ändert. Gefragt ist, was die Stufe insgesamt
    /// gekostet hat — nicht der letzte Anlauf.
    @Test func mehrfacheBeitraegeDerselbenPhaseAddierenSich() {
        let zaehler = SourceSwitchTimingRecorder(sourceID: quelle, kind: .quellenwechsel)
        zaehler.add(.kategorien, .milliseconds(120))
        zaehler.add(.kategorien, .milliseconds(80))

        #expect(zaehler.report(outcome: .fertig).phases[.kategorien] == 200)
    }

    /// **Ohne laufende Messung läuft die Arbeit trotzdem.** Eine Diagnose darf das gemessene
    /// Verhalten nie davon abhängig machen, ob gerade gemessen wird.
    @Test func ohneZaehlerLaeuftDerAbschnittTrotzdem() async {
        let leer: SourceSwitchTimingRecorder? = nil
        var gelaufen = false

        await leer.measuring(.kategorien) { gelaufen = true }

        #expect(gelaufen)
    }

    // MARK: - Am Koordinator

    /// **Der Koordinator ist prozessweit geteilt** (Muster wie `SourceSwitchImageStageHostedTests`),
    /// also bringt jeder Test ihn zuerst in einen bekannten Ruhezustand. Ohne das erbt er den
    /// Zustand des vorherigen Tests — und ein Test, dessen Ergebnis von der Reihenfolge abhängt,
    /// belegt nichts.
    private func makeIdleCoordinator() -> SourceSwitchCoordinator {
        let coordinator = SourceSwitchCoordinator.shared
        coordinator.cancelPreparationWork()
        _ = coordinator.finishSwitch(targetID: UUID())
        return coordinator
    }

    /// Ein gescheiterter Wechsel am geteilten Koordinator, samt allem, was der Test danach
    /// braucht. Als benannter Typ statt eines Tupels — drei Rückgabewerte in Klammern sind an der
    /// Aufrufstelle nur noch an ihrer Reihenfolge zu unterscheiden.
    private struct FehlgeschlagenerWechsel {
        let coordinator: SourceSwitchCoordinator
        let zielID: UUID
        let ersterZaehler: SourceSwitchTimingRecorder
    }

    /// Setzt den geteilten Koordinator auf einen gescheiterten Wechsel.
    private func makeFailedSwitch() throws -> FehlgeschlagenerWechsel {
        let coordinator = makeIdleCoordinator()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ziel = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Ziel",
            credentialRef: UUID(), createdAt: Date()
        )

        coordinator.request(authorization: .system(.activeSourceReconciliation), target: ziel, committedSourceID: UUID(), container: container)
        let ersterZaehler = try #require(coordinator.handoverTiming)
        coordinator.fail("Test")

        return FehlgeschlagenerWechsel(
            coordinator: coordinator, zielID: ziel.id, ersterZaehler: ersterZaehler
        )
    }

    /// **Der Regressionstest zum Befund**: Fehlschlag, „Erneut versuchen",
    /// Erfolg — das müssen ZWEI Zeilen sein. Vorher schrieb der geglückte zweite Anlauf gar keine,
    /// weil `retry()` an der Zählererzeugung vorbeiging. Eine Messreihe, der die Wiederholungen
    /// fehlen, wählt aus, was in ihr landet.
    @Test func fehlschlagUndErneuterVersuchErgebenZweiGetrennteZeilen() throws {
        let wechsel = try makeFailedSwitch()
        let coordinator = wechsel.coordinator
        let ersterZaehler = wechsel.ersterZaehler
        defer {
            coordinator.cancelPreparationWork()
            _ = coordinator.finishSwitch(targetID: UUID())
        }

        #expect(ersterZaehler.reportedReport?.outcome == .fehlgeschlagen)

        coordinator.retry()

        let zweiterZaehler = try #require(coordinator.handoverTiming)
        #expect(zweiterZaehler !== ersterZaehler)
        #expect(zweiterZaehler.kind == .quellenwechsel)
        #expect(zweiterZaehler.belongs(to: wechsel.zielID))
        // Der Fehlversuch bleibt unangetastet — der zweite Anlauf überschreibt seine Zeile nicht.
        #expect(ersterZaehler.reportedReport?.outcome == .fehlgeschlagen)

        coordinator.recordCompletion()

        #expect(zweiterZaehler.reportedReport?.outcome == .fertig)
        #expect(coordinator.handoverTiming == nil)
    }

    /// Ohne vorherigen Fehler tut „Erneut versuchen" nichts — und darf deshalb auch keine Messung
    /// beginnen. Sonst entstünde eine Zeile für eine Übergabe, die nie stattgefunden hat.
    @Test func ohneVorherigenFehlerBeginntErneutVersuchenKeineMessung() {
        let coordinator = makeIdleCoordinator()
        defer { _ = coordinator.finishSwitch(targetID: UUID()) }

        coordinator.retry()

        #expect(coordinator.handoverTiming == nil)
    }

    /// Der Selbstneustart der Kategorienstufe ist **derselbe** Versuch, kein neuer: Ändert sich der
    /// Katalog mitten im Lauf, ruft die Stufe sich erneut auf. Ein zweiter Zähler dort würde die
    /// bereits gemessene Zeit des ersten Anlaufs verwerfen.
    @Test func einSelbstneustartBehaeltDenLaufendenZaehler() throws {
        let coordinator = makeIdleCoordinator()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ziel = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Ziel",
            credentialRef: UUID(), createdAt: Date()
        )
        coordinator.request(authorization: .system(.activeSourceReconciliation), target: ziel, committedSourceID: UUID(), container: container)
        defer {
            coordinator.cancelPreparationWork()
            _ = coordinator.finishSwitch(targetID: UUID())
        }
        let laufender = try #require(coordinator.handoverTiming)
        laufender.add(.kategorien, .milliseconds(70))

        coordinator.startCategoryPreparation(operationID: coordinator.operationID, target: ziel)

        #expect(coordinator.handoverTiming === laufender)
        #expect(laufender.report(outcome: .fertig).phases[.kategorien] == 70)
    }
}
