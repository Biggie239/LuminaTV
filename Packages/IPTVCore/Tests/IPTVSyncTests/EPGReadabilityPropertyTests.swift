import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// **Eigenschaftstest „Lesbarkeit nimmt nicht ab"** (B-905 PR 4, Plan §9.3, Fehlerklasse C; §21.11).
///
/// Für jede Kombination aus Bestandszustand, Einstellung und Übergang wird nach **jedem Schritt** die
/// Menge der lesbaren Sendungen mit der vor dem Schritt verglichen — über die echte Rasterlesung
/// (`ProgrammeStore.programmes`) bei offenem Freigabeschalter, gegen einen echten In-Memory-Store. Sie
/// darf nur schrumpfen, wenn der Schritt einen der erlaubten Gründe trägt (`Allowance`).
///
/// **Was „lesbar" heißt:** jede Sendung, die die Rasterlesung über das ganze
/// Zeitfenster der Fixtures liefert — als Leser, Sender, Beginn, Ende und Titel. Verschwindet auf einem
/// weiterhin belegten Sender eine einzelne Sendung, zählt das als Verlust
/// (`aSingleLostProgrammeOnAnOccupiedChannelIsCaught`).
///
/// **Ausnahmen aus Erwartung und Beobachtung, nie aus der Produktionsregel:** Ein Import darf Sendungen
/// von P nur ersetzen, wenn die Tabelle §4.4 — hier im Test als `expectedOwnImportWrites` nachgebaut — das
/// Schreiben erlaubt **und** der Umschwenk tatsächlich stattfand (Marker von P gewechselt). Ein anderer
/// Leser darf dabei eine Sendung aus dem Bestand von P nur verlieren, wenn er auf demselben Sender
/// weiterhin eine Sendung sieht (die neue Fassung). Räumen, Abruf und Handlungen ebenso nach beobachtetem
/// Ausgang und erwartetem Grund.
///
/// **Zwei Leser:** die Playlist P selbst und eine zweite Playlist Q auf demselben Gerät. Q liest den
/// Bestand von P mit, wenn P Stellvertreter der übernommenen Quelle E ist (Plan §4.2 Regel 2) oder ein
/// nicht übernommenes Marker-Altfeld trägt (Regel 3) — und den Altpool. Nur so wird sichtbar, wenn ein
/// Schritt an P etwas wegnimmt, das eine **andere** Playlist liest (C10).
///
/// **Mit und ohne Kennungsliste (§21.11):** Jede Lesung läuft zweimal, einmal mit und einmal ohne Liste
/// (`setChannelListsEnabledForTesting`); beide müssen dasselbe ergeben.
@Suite struct EPGReadabilityPropertyTests {
    // MARK: - Die Achsen

    /// Der Bestand von P vor dem ersten Schritt (Plan §9.3 „Zustände").
    enum StoreState: String, CaseIterable, Sendable {
        case empty = "leer"
        case generationless = "generationslos ohne Marker"
        case legacyPool = "Altpool"
        case providerMarker = "Marker mit Anbieterdaten"
        case customMarker = "Marker mit Herkunft custom"
    }

    /// Die Einstellung der Playlist auf diesem Gerät (Plan §9.3 „Einstellungen").
    enum Setting: String, CaseIterable, Sendable {
        case none = "kein Altfeld"
        case markerWithAddress = "Marker-Altfeld mit Adresse"
        case markerWithoutAddress = "Marker-Altfeld ohne lokale Adresse"
        case appleTVOnly = "Adresse nur auf Apple TV"

        var marker: Bool { self == .markerWithAddress || self == .markerWithoutAddress }
        var localAddress: String? {
            self == .markerWithAddress || self == .appleTVOnly ? AdoptionFixture.legacyAddress : nil
        }
        var isAppleTV: Bool { self == .appleTVOnly }
    }

    /// Ausgang eines Abrufs der übernommenen Quelle.
    enum FetchResult: String, Sendable { case success = "Erfolg", failure = "Fehler", cancel = "Abbruch" }

    /// Ein Schritt eines Übergangs.
    enum Step: Sendable, CustomStringConvertible {
        /// Update auf 2.0: dieselben Daten, gelesen erst mit geschlossenem, dann mit offenem Schalter.
        case update
        /// Eine Nutzerhandlung am Altfeld oder an der übernommenen Quelle (übernimmt beim ersten Mal).
        case act(EPGAdoptionAction)
        /// Dieselbe Handlung auf einem anderen Gerät; die Zeilen treffen aus iCloud ein.
        case remote(EPGAdoptionAction)
        /// Erster oder weiterer Abruf der übernommenen Quelle.
        case fetch(FetchResult)
        /// Voller Import der Playlist (Kopf mit Adresse, ableitbare Adresse).
        case fullImport
        /// Voller Import, nachdem der Anbieter keine Adresse mehr nennt (Leerpfad).
        case emptyPathImport
        /// Stille Erneuerung.
        case silentRefresh
        /// Fünf Quellen treffen aus iCloud ein und stehen vor E.
        case overflow
        /// Aufräumlauf: Räumregel R1/R2, wenn fällig.
        case clear
        /// Mit geschlossenem Freigabeschalter: voller Import, stille Erneuerung, Räumen, Nachzug.
        case closedGateRun
        /// Die Playlist wird gelöscht.
        case deletePlaylist
        /// Die App wird zurückgesetzt: lokaler Store und Adressen leer.
        case reset

        var description: String {
            switch self {
            case .update: "Update auf 2.0"
            case .act(let action): "Handlung \(action)"
            case .remote(let action): "aus iCloud \(action)"
            case .fetch(let result): "Abruf \(result.rawValue)"
            case .fullImport: "Vollimport"
            case .emptyPathImport: "Leerpfad-Import"
            case .silentRefresh: "stille Erneuerung"
            case .overflow: "Überlauf"
            case .clear: "Aufräumlauf"
            case .closedGateRun: "Freigabeschalter zu"
            case .deletePlaylist: "Playlist löschen"
            case .reset: "Reset"
            }
        }
    }

    /// Ein Übergang aus §9.3: eine Folge von Schritten.
    struct Script: Sendable {
        let name: String
        let steps: [Step]
    }

    static let newAddress = "https://neu.example.test/guide.xml"

    /// Die sieben Handlungen (Anbieter-Schalter in beide Richtungen getrennt).
    static let actions: [EPGAdoptionAction] = [
        .rename("Umbenannt"), .setAddress(newAddress), .setEnabled(false), .setInterval(hours: 12), .moveTo(position: 0),
        .delete, .setProviderEnabled(true), .setProviderEnabled(false), .setProviderInterval(hours: 12)
    ]

    /// Die Übergänge aus §9.3, soweit in PR 4 ausführbar. Nicht dabei: Abgleich-Durchlauf und Kopplung
    /// (PR 5, PR 8).
    static let scripts: [Script] = {
        let rename = Step.act(.rename("Umbenannt"))
        var all: [Script] = [Script(name: "Update auf 2.0", steps: [.update])]
        all += actions.map { Script(name: "Übernahme durch \($0)", steps: [.act($0)]) }
        all += actions.map { Script(name: "Übernahme aus iCloud durch \($0)", steps: [.remote($0)]) }
        all += [
            Script(name: "erster Abruf Erfolg", steps: [rename, .fetch(.success)]),
            Script(name: "erster Abruf Fehler", steps: [rename, .fetch(.failure)]),
            Script(name: "erster Abruf Abbruch", steps: [rename, .fetch(.cancel)]),
            Script(name: "Quelle ab- und einschalten", steps: [rename, .act(.setEnabled(false)), .act(.setEnabled(true))]),
            Script(name: "Quelle löschen", steps: [rename, .act(.delete)]),
            Script(name: "Anbieter an, aus, wieder an", steps: [
                .act(.setProviderEnabled(true)), .act(.setProviderEnabled(false)), .act(.setProviderEnabled(true))
            ]),
            Script(name: "Vollimport", steps: [.fullImport]),
            Script(name: "Vollimport nach Übernahme", steps: [rename, .fullImport]),
            Script(name: "Vollimport bei ausdrücklich an", steps: [.act(.setProviderEnabled(true)), .fullImport]),
            Script(name: "Vollimport nach Löschen der Quelle", steps: [.act(.delete), .fullImport]),
            Script(name: "Leerpfad-Import", steps: [.emptyPathImport]),
            Script(name: "Leerpfad-Import nach Übernahme", steps: [rename, .emptyPathImport]),
            Script(name: "Leerpfad-Import bei ausdrücklich an", steps: [.act(.setProviderEnabled(true)), .emptyPathImport]),
            Script(name: "Leerpfad-Import nach Löschen der Quelle", steps: [.act(.delete), .emptyPathImport]),
            Script(name: "stille Erneuerung", steps: [.silentRefresh]),
            Script(name: "stille Erneuerung nach Übernahme", steps: [rename, .silentRefresh]),
            Script(name: "stille Erneuerung bei ausdrücklich an", steps: [.act(.setProviderEnabled(true)), .silentRefresh]),
            Script(name: "Überlauf vor dem ersten Abruf", steps: [rename, .overflow]),
            Script(name: "Überlauf nach dem ersten Abruf", steps: [rename, .fetch(.success), .overflow]),
            Script(name: "Umschwenk der externen Quelle", steps: [rename, .fetch(.success), .fetch(.success)]),
            Script(name: "Aufräumlauf ohne Zeilen", steps: [.clear]),
            Script(name: "Aufräumlauf nach Übernahme", steps: [rename, .clear]),
            Script(name: "Aufräumlauf nach Löschen der Quelle", steps: [.act(.delete), .clear]),
            Script(name: "Aufräumlauf bei ausdrücklich aus", steps: [.act(.setProviderEnabled(false)), .clear]),
            Script(name: "Aufräumlauf nach sichtbarem Ersatz", steps: [rename, .fetch(.success), .clear]),
            Script(name: "Aufräumlauf bei ausdrücklich an nach Abruf", steps: [
                .act(.setProviderEnabled(true)), .fetch(.success), .clear
            ]),
            Script(name: "Freigabeschalter zu nach Übernahme", steps: [rename, .closedGateRun]),
            Script(name: "Freigabeschalter zu bei ausdrücklich aus", steps: [.act(.setProviderEnabled(false)), .closedGateRun]),
            Script(name: "Freigabeschalter zu nach Löschen der Quelle", steps: [.act(.delete), .closedGateRun]),
            Script(name: "Playlist löschen", steps: [.deletePlaylist]),
            Script(name: "Playlist löschen nach Übernahme", steps: [rename, .deletePlaylist]),
            Script(name: "Reset", steps: [.reset]),
            Script(name: "Reset nach sichtbarem Ersatz", steps: [rename, .fetch(.success), .reset])
        ]
        return all
    }()

    struct Combination: Sendable, CustomTestStringConvertible {
        let state: StoreState
        let setting: Setting
        let script: Script
        var testDescription: String { "\(state.rawValue) · \(setting.rawValue) · \(script.name)" }
    }

    static let combinations: [Combination] = StoreState.allCases.flatMap { state in
        Setting.allCases.flatMap { setting in
            scripts.map { Combination(state: state, setting: setting, script: $0) }
        }
    }

    // MARK: - Der Test

    @Test(arguments: combinations)
    func readabilityNeverDecreasesWithoutAnAllowedReason(_ item: Combination) async throws {
        let world = try await ReadabilityWorld(state: item.state, setting: item.setting)
        var before = try await world.readable(gateIsOpen: true)
        for step in item.script.steps {
            if case .update = step { before = try await world.readable(gateIsOpen: false) }
            let allowance = try await world.run(step)
            let after = try await world.readable(gateIsOpen: true)
            let forbidden = Self.forbiddenLosses(before: before, after: after, allowance: allowance)
            #expect(
                forbidden.isEmpty,
                "Lesbarkeit nimmt ab bei „\(step)“ (\(item.testDescription)): verloren \(forbidden.map(\.description).sorted())"
            )
            before = after
        }
    }

    /// Die Matrix ist so groß, wie der Bericht sagt — und jede Achse ist vollständig belegt.
    @Test func theMatrixCoversEveryAxis() {
        #expect(Self.combinations.count == StoreState.allCases.count * Setting.allCases.count * Self.scripts.count)
        #expect(Self.combinations.count == 5 * 4 * 52)
    }

    /// **Negativtest:** Auf einem weiterhin belegten Sender verschwindet genau eine Sendung — die Prüfung
    /// schlägt an. Gegen den echten Store: zwei Sendungen auf `das.de`, eine wird gelöscht.
    @Test func aSingleLostProgrammeOnAnOccupiedChannelIsCaught() async throws {
        let world = try await ReadabilityWorld(state: .providerMarker, setting: .markerWithAddress)
        let id = world.fx.playlist.id
        let generation = try #require(try world.fx.meta(id)?.activeProgrammeGeneration)
        let context = ModelContext(world.fx.container)
        context.insert(CachedProgramme(
            channelTvgID: "das.de", title: "Zweite", start: EPGReadOrderFixture.at(60), stop: EPGReadOrderFixture.at(90),
            sourceID: id, generation: generation
        ))
        try context.save()
        let before = try await world.readable(gateIsOpen: true)

        try context.delete(model: CachedProgramme.self, where: #Predicate { $0.title == "Zweite" })
        try context.save()
        let after = try await world.readable(gateIsOpen: true)

        let forbidden = Self.forbiddenLosses(before: before, after: after, allowance: .none)
        #expect(forbidden.count == 1)
        #expect(forbidden.allSatisfy { $0.reader == "P" && $0.channel == "das.de" && $0.title == "Zweite" })
        #expect(after.contains { $0.reader == "P" && $0.channel == "das.de" }, "der Sender bleibt belegt")
        // Dieselbe Prüfung auf Sender-Ebene (der alte Maßstab) hätte nichts bemerkt.
        #expect(Set(before.map { "\($0.reader)|\($0.channel)" }) == Set(after.map { "\($0.reader)|\($0.channel)" }))
    }

    /// **Negativtest:** Beim erlaubten Räumen verschwindet zusätzlich eine unbeteiligte
    /// Altpool-Sendung — Q verliert sie, und die Prüfung schlägt an.
    @Test func anUninvolvedLegacyPoolLossDuringAnAllowedClearingIsCaught() async throws {
        let world = try await ReadabilityWorld(state: .providerMarker, setting: .markerWithAddress)
        try world.fx.insertLegacyRow("alt.de", "Altpool", sourceID: nil)
        try await world.fx.adoption.adopt(playlist: world.fx.playlist, action: .setProviderEnabled(false))
        let before = try await world.readable(gateIsOpen: true)
        #expect(before.contains { $0.reader == "Q" && $0.title == "Altpool" })

        let allowance = try await world.run(.clear)
        let context = ModelContext(world.fx.container)
        try context.delete(model: CachedProgramme.self, where: #Predicate { $0.title == "Altpool" })
        try context.save()
        let after = try await world.readable(gateIsOpen: true)

        let forbidden = Self.forbiddenLosses(before: before, after: after, allowance: allowance)
        #expect(forbidden.map(\.title) == ["Altpool"])
        #expect(forbidden.allSatisfy { $0.reader == "Q" })
    }

    /// Ein anderer Leser darf eine Sendung aus dem Bestand von P bei einem eigenen Import nur verlieren,
    /// wenn ihm der Sender nicht leer wird.
    @Test func anotherReaderMayOnlyLoseAReplacedProgrammeOfP() {
        let old = Reading(reader: "Q", channel: "das.de", start: .distantPast, stop: .distantFuture, title: "Eigen alt")
        let new = Reading(reader: "Q", channel: "das.de", start: .distantPast, stop: .distantFuture, title: "Eigen neu")
        #expect(Self.forbiddenLosses(before: [old], after: [new], allowance: .ownImport).isEmpty)
        #expect(Self.forbiddenLosses(before: [old], after: [], allowance: .ownImport) == [old])
        let pool = Reading(reader: "Q", channel: "alt.de", start: .distantPast, stop: .distantFuture, title: "Altpool")
        #expect(Self.forbiddenLosses(before: [pool], after: [], allowance: .ownImport) == [pool], "kein Bestand von P")
    }
}

// MARK: - Erlaubte Gründe

/// Eine lesbare Sendung: Leser, Sender, Beginn, Ende, Titel.
struct Reading: Hashable, Sendable, CustomStringConvertible {
    let reader: String
    let channel: String
    let start: Date
    let stop: Date
    let title: String
    var description: String { "\(reader)|\(channel)|\(Int(start.timeIntervalSince1970))|\(title)" }
}

extension EPGReadabilityPropertyTests {
    /// Welche Verluste ein Schritt tragen darf (Plan §9.3: Quelle gelöscht, Quelle ausgeschaltet,
    /// Anbieter ausdrücklich aus, gelungener Ersatz-Umschwenk, Playlist gelöscht, Reset — und der
    /// Überlauf wie E17, Nutzerentscheid B-905 PR 4: Rutscht E aus den ersten fünf, verlieren alle Leser
    /// E, auch Q über den Stellvertreter P).
    enum Allowance: Sendable {
        case none
        /// Jeder Verlust ist erlaubt — der Schritt trägt einen der Gründe für alle Leser.
        case everyone
        /// Ein gelungener eigener Import von P, den die erwartete Tabelle erlaubt: P darf alles verlieren
        /// (auch der Leerpfad, wenn die Playlist keine Adresse mehr nennt — wie heute); ein anderer Leser nur
        /// eine Sendung aus dem Bestand von P, und nur, wenn ihm derselbe Sender belegt bleibt.
        case ownImport
        /// Nur Sendungen der **betroffenen Bestände**: Räumen, Ersatzabruf, Überlauf und
        /// die Handlungen „Quelle löschen/ausschalten", „Anbieter aus". Der Altpool zählt zur eigenen
        /// Lesespur des Lesers: Nur P darf ihn verlieren, und nur, wenn der eigene Bestand von P betroffen ist.
        case stores(Set<AffectedStore>)
    }

    /// Ein Bestand, dessen Sendungen ein Schritt mitnehmen darf.
    enum AffectedStore: Sendable, Hashable {
        /// Der eigene Bestand von P — samt seiner Lesespur (generationslos, Altpool) für P selbst.
        case ownP
        /// Der Bestand der übernommenen Quelle E.
        case external
    }

    /// Gehört diese Sendung zu einem der Bestände?
    static func belongs(_ reading: Reading, to stores: Set<AffectedStore>) -> Bool {
        if ownStoreTitles.contains(reading.title) { return stores.contains(.ownP) }
        if reading.title.hasPrefix("Extern") { return stores.contains(.external) }
        if reading.title == "Altpool" { return reading.reader == "P" && stores.contains(.ownP) }
        return false
    }

    /// Titel, die nur im Bestand von P liegen können (Fixtures und Importe).
    static let ownStoreTitles: Set<String> = [
        "Eigen alt", "Anbieter alt", "Ohne Generation", "Eigen neu", "Anbieter neu", "Abgeleitet", "Zweite"
    ]

    /// Die Verluste, die kein Grund deckt.
    static func forbiddenLosses(before: Set<Reading>, after: Set<Reading>, allowance: Allowance) -> Set<Reading> {
        let lost = before.subtracting(after)
        switch allowance {
        case .none: return lost
        case .everyone: return []
        case .stores(let stores):
            return lost.filter { !belongs($0, to: stores) }
        case .ownImport:
            return lost.filter { reading in
                guard reading.reader != "P" else { return false }
                guard ownStoreTitles.contains(reading.title) else { return true }
                return !after.contains { $0.reader == reading.reader && $0.channel == reading.channel }
            }
        }
    }
}
