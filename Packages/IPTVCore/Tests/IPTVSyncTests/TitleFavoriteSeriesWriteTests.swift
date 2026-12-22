#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a (Plan §29.23.5 TS1 bis TS8, TS14 bis TS17, W12-S, W13-S, Korrektur D8): Der Titel-Favorit einer Serie im
/// Repository, in beiden Formen — `[X]` die Xtream-Serie (Stream-Anker), `[M]` die M3U-Serie (Verzeichnis-Anker). Jeder Test
/// läuft am echten Weg (`setTitleFavorite` mit frischem Repository je Tipp); Ordnung gibt es nur über Haken und Zähler.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Schreib-Gate, seine Generation und der Schalter sind Prozesszustand).
/// Eine Zeile der Gate-Tabelle W12-S/W13-S: Form, vorbelegte Kennung, Absicht.
struct GateClosedVariant: Sendable, CustomTestStringConvertible {
    let form: TitleForm
    let prefilled: Bool
    let intent: TitleFavoriteTicket.Intent
    var testDescription: String {
        "\(form.testDescription), Kennung \(prefilled ? "vorbelegt" : "leer"), \(intent == .on ? "on" : "off")"
    }

    static let all: [GateClosedVariant] = TitleForm.series.flatMap { form in
        [false, true].flatMap { prefilled in
            [TitleFavoriteTicket.Intent.on, .off].map { GateClosedVariant(form: form, prefilled: prefilled, intent: $0) }
        }
    }
}

extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie, Schreiben (B-908 P5b-3a)") struct TitleFavoriteSeriesWrites {
        // MARK: - Setzen und Entfernen

        @Test(arguments: TitleForm.series) func ts1SetzenLegtGenauEineZeileMitDemUrsprungAlsAnkerInDerFormIhrerArtAn(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            #expect(try await bed.tap(.on) == .applied)
            let rows = try bed.rows()
            #expect(rows.count == 1)
            let row = try #require(rows.first)
            #expect(row.sourceID == bed.source)
            #expect(row.kind == .series, "die Art der Serie, nicht fest Film")
            #expect(row.titleKey == bed.key, "die Kennung kommt über den Trichter in die neue Zeile")
            switch form {
            case .directory:
                #expect(row.channelStreamID.isEmpty, "Verzeichnis-Anker: keine Stream-Kennung")
                #expect(row.seriesKey == FavoriteBed.directoryKey)
                #expect(row.seriesGroupTitle == FavoriteBed.group(of: "11"))
                #expect(row.migratedFromStreamID == nil)
            default:
                #expect(row.channelStreamID == "11", "Stream-Anker: die Kennung der Serie")
                #expect(row.seriesKey == nil && row.seriesGroupTitle == nil)
            }
        }

        @Test func ts1bDieVerzeichnisZeileHatDieFormVonToggleSeries() async throws {
            let bed = try FavoriteBed(form: .directory)
            #expect(try await bed.tap(.on) == .applied)
            let created = try #require(try bed.rows().first)
            let reference = try FavoriteBed(form: .directory)
            let repository = FavoriteRepository.make(modelContainer: reference.container)
            try await repository.toggleSeries(
                sourceID: reference.source, groupTitle: FavoriteBed.group(of: "11"), seriesKey: FavoriteBed.directoryKey
            )
            let legacy = try #require(try reference.rows().first)
            #expect(created.channelStreamID == legacy.channelStreamID)
            #expect(created.seriesKey == legacy.seriesKey && created.seriesGroupTitle == legacy.seriesGroupTitle)
            #expect(created.kind == legacy.kind && created.migratedFromStreamID == legacy.migratedFromStreamID)
            #expect(try await repository.isSeriesFavorite(
                sourceID: reference.source, groupTitle: FavoriteBed.group(of: "11"), seriesKey: FavoriteBed.directoryKey
            ), "die Zeile des Titel-Favoriten ist für den Alt-Weg dieselbe Serien-Identität")
            // Der Alt-Leser im Container des Titel-Tipps selbst: findet er die tatsächlich erzeugte Zeile?
            let tipRepository = FavoriteRepository.make(modelContainer: bed.container)
            #expect(try await tipRepository.isSeriesFavorite(
                sourceID: bed.source, groupTitle: FavoriteBed.group(of: "11"), seriesKey: FavoriteBed.directoryKey
            ), "der Alt-Leser findet die vom Titel-Tipp erzeugte Zeile")
        }

        @Test(arguments: TitleForm.series) func ts2EntfernenLoeschtAlleMitgliedszeilenAllerFassungenSamtDuplikaten(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            try bed.anchor("11")
            try bed.anchor("12", key: bed.key)
            try bed.anchor("11")
            let foreign = try bed.anchor("11", source: UUID())
            let other = try bed.snapshot().filter { $0.id == foreign }
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.snapshot() == other, "nur die Zeile einer fremden Quelle bleibt, bitgleich")
        }

        @Test(arguments: TitleForm.series) func ts3SetzenMitMitgliedAufEinerAnderenFassungLaesstAlleZeilenBitgleich(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            try bed.anchor("12")
            try bed.anchor("11", key: "t:fremd")
            let before = try bed.snapshot()
            #expect(try await bed.tap(.on, stream: "11") == .unchanged)
            #expect(try bed.snapshot() == before, "keine neue Zeile, keine Kennung nachgestempelt")
        }

        // MARK: - Sperre, Kategorie, Deck

        @Test(arguments: TitleForm.series) func ts4UrsprungGesperrtLehntOhneZeileAb(_ form: TitleForm) async throws {
            let source = UUID()
            let bed = try FavoriteBed(
                source: source, lock: FavoriteBed.locked(versions: ["11"], form: form, source: source), form: form
            )
            #expect(try await bed.tap(.on, stream: "11") == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series) func ts5EntfernenLaesstDieZeileEinerGesperrtenFassungBitgleichStehen(_ form: TitleForm) async throws {
            let source = UUID()
            let bed = try FavoriteBed(
                source: source, lock: FavoriteBed.locked(versions: ["12"], form: form, source: source), form: form
            )
            try bed.anchor("11")
            try bed.anchor("12")
            let locked = try bed.snapshot().first { $0.stream == "12" || $0.group == FavoriteBed.group(of: "12") }
            #expect(try await bed.tap(.off, stream: "11") == .applied)
            #expect(try bed.snapshot() == [try #require(locked)], "die gesperrte Fassung bleibt bitgleich")
        }

        @Test(arguments: TitleForm.series) func ts7AusgeblendeteKategorieZaehltNichtZumDeck(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(versions: ["11"], form: form)
            try bed.channel("12", group: "Versteckt")
            try bed.hide("Versteckt")
            try bed.anchor("12", group: "Versteckt")
            let hidden = try bed.snapshot()
            // Die Zeile der ausgeblendeten Fassung ist kein Mitglied: Setzen legt eine eigene an, Entfernen lässt sie stehen.
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.snapshot().count == 2)
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.snapshot() == hidden)
        }

        @Test(arguments: TitleForm.series) func ts8AllesGesperrtLehntOhneLesungAb(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(lock: .lockEverything, form: form)
            let reads = FavoriteReadLog()
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket, probe: reads.probe) == .rejected(.lockEverything))
            #expect(reads.all.isEmpty, "„alles gesperrt“ lehnt ab, bevor etwas gelesen wird")
            #expect(try bed.rows().isEmpty)
        }

        // MARK: - Gate je Prüfzeitpunkt, Kennung bleibt (W12-S, W13-S)

        @Test(arguments: GateClosedVariant.all)
        func w12sUndW13sBeiGeschlossenemGateBleibenAlleZeilenUndKennungenBitgleich(_ variant: GateClosedVariant) async throws {
            let (form, prefilled, intent) = (variant.form, variant.prefilled, variant.intent)
            let bed = try FavoriteBed(form: form)
            try bed.anchor("11", key: prefilled ? bed.key : nil)
            try bed.anchor("12")
            let before = try bed.snapshot()
            let reads = FavoriteReadLog()
            let ticket = await bed.run { bed.ticket(intent) }
            #expect(try await bed.set(ticket, probe: reads.probe, gate: false) == .rejected(.gate))
            #expect(try bed.snapshot() == before, "auch eine bereits gefüllte Kennung bleibt, eine leere bleibt leer")
            #expect(reads.all.isEmpty, "vor dem Tor geschlossen: nichts gelesen")
            if !prefilled { #expect(try bed.rows().allSatisfy { $0.titleKey == nil }) }
        }

        // MARK: - Quelle, Lesungen, Formtrennung

        @Test(arguments: TitleForm.series) func ts14DieGeloeschteQuelleLaesstOnWerfenUndLegtKeineZeileAn(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(withSource: false, form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            await #expect(throws: ImportError.self) { try await bed.set(ticket) }
            #expect(try bed.rows().isEmpty)
            #expect(try await bed.tap(.off) == .unchanged, "Entfernen ohne Mitglied prüft die Quelle nicht")
        }

        @Test(arguments: TitleForm.series) func ts15DieLesungenImTorSindGenauDieErwartetenUndNachDerAnnahmeKommtKeineMehr(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let reads = Mutex<[TitleFavoriteRead]>([])
            let readsAtAccept = Mutex<Int?>(nil)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.read = { read in reads.withLock { $0.append(read) } }
            probe.afterAccept = { readsAtAccept.withLock { $0 = reads.withLock { $0.count } } }
            #expect(try await bed.tap(.on, probe: probe) == .applied)
            #expect(reads.withLock { $0 } == [.deckAttempt, .favoriteRows, .sourceExists])
            #expect(readsAtAccept.withLock { $0 } == 3, "im Abschnitt kommt keine Lesung mehr hinzu")

            reads.withLock { $0 = [] }
            #expect(try await bed.tap(.off, probe: probe) == .applied)
            #expect(reads.withLock { $0 } == [.deckAttempt, .favoriteRows], "Entfernen prüft die Quelle nicht")
        }

        @Test(arguments: TitleForm.series) func ts16DieFormenSindGetrenntOffLaesstDieZeileDerAnderenFormStehen(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            // Die Zeile der eigenen Form (Mitglied) und die der anderen Form für dieselbe Fassung.
            let own = try bed.anchor("11")
            let alien: UUID
            switch form {
            case .directory: alien = try bed.favorite("11", kind: .series)
            default: alien = try bed.favorite("", kind: .series, seriesKey: FavoriteBed.directoryKey, group: FavoriteBed.group(of: "11"))
            }
            let alienRow = try bed.snapshot().filter { $0.id == alien }
            #expect(try await bed.tap(.on) == .unchanged, "die eigene Zeile ist Mitglied")
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.snapshot() == alienRow, "nur die Zeile der eigenen Form (\(own)) ist gelöscht")
            // Ohne eigene Zeile zählt die der anderen Form nicht als Mitglied: Setzen legt eine eigene an.
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.snapshot().count == 2)
        }

        // MARK: - TS17: ein echter Speicherfehler

        /// Der Fehler kommt aus dem echten `save()` eines schreibgeschützten Stores (siehe `FavoriteDiskBed`) und läuft durch
        /// `saveUnlessResetting` wie jeder Speicherfehler. Geprüft wird, was danach im **Kontext des Repositories selbst**
        /// steht: Läge die fehlgeschlagene Zeile dort noch, bliebe sie Mitglied und würde beim nächsten erfolgreichen Speichern
        /// mitgeschrieben. Ein Schreibvorgang desselben Repositories lässt sich danach nicht mehr erfolgreich ausführen (der
        /// Store bleibt schreibgeschützt); belegt ist der Weiterbetrieb für Lesungen und Absichten ohne Speichern.
        @Test(arguments: TitleForm.series) func ts17aEinEchterSpeicherfehlerBeiOnRolltZurueckUndDasRepositoryBleibtBenutzbar(_ form: TitleForm) async throws {
            let disk = try FavoriteDiskBed(form: form)
            defer { disk.tearDown() }
            let bed = disk.bed
            let repository = disk.failingRepository()
            let failing = await bed.run { bed.ticket(.on, stream: "11") }
            await #expect(throws: (any Error).self) { try await bed.set(failing, repository: repository) }
            #expect(try bed.rows().isEmpty, "ein frischer Kontext zeigt nichts")
            #expect(try await !bed.repositorySees("11", in: repository), "auch der Kontext des Repositories hält die Zeile nicht fest")

            // Derselbe Weg, noch einmal: Er scheitert ebenso und häuft nichts an.
            let again = await bed.run { bed.ticket(.on, stream: "12") }
            await #expect(throws: (any Error).self) { try await bed.set(again, repository: repository) }
            #expect(try await !bed.repositorySees("11", in: repository))
            #expect(try await !bed.repositorySees("12", in: repository))
            // Das Repository bleibt benutzbar: Eine Absicht ohne Schreibvorgang läuft durch.
            let off = await bed.run { bed.ticket(.off, stream: "11") }
            #expect(try await bed.set(off, repository: repository) == .unchanged)
            #expect(try bed.rows().isEmpty, "nichts wurde nachträglich gespeichert")
        }

        @Test(arguments: TitleForm.series)
        func ts17bEinEchterSpeicherfehlerBeiOffMitMehrerenMitgliedernRolltAlleLoeschungenZurueck(_ form: TitleForm) async throws {
            let disk = try FavoriteDiskBed(form: form)
            defer { disk.tearDown() }
            let bed = disk.bed
            let repository = disk.failingRepository()
            try bed.anchor("11")
            try bed.anchor("12", key: bed.key)
            try bed.anchor("11")
            let before = try bed.snapshot()
            let failing = await bed.run { bed.ticket(.off) }
            await #expect(throws: (any Error).self) { try await bed.set(failing, repository: repository) }
            #expect(try bed.snapshot() == before, "ein frischer Kontext zeigt alle drei Zeilen bitgleich")
            #expect(try await bed.repositorySees("11", in: repository), "im Kontext des Repositories sind die Löschungen zurückgenommen")
            #expect(try await bed.repositorySees("12", in: repository))

            // Wären sie liegen geblieben, sähe der nächste Tipp keine Mitglieder mehr und meldete `unchanged`.
            let again = await bed.run { bed.ticket(.off) }
            await #expect(throws: (any Error).self) { try await bed.set(again, repository: repository) }
            #expect(try bed.snapshot() == before)
        }
    }
}
#endif
