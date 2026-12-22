import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P6-8b: „Zustand setzen“ der eigenen Zeile (Stream-Identität und M3U-Verzeichnisidentität). Die Funktion prüft und schreibt
/// in **einem** Schritt unter dem Nutzerdaten-Tor; zwei überlappende Aufträge derselben Absicht kehren sich nie um (der Umschalter tat es).
@Suite struct FavoriteSetStateTests {
    /// Beide Formen mit derselben Oberfläche, damit jeder Test sie gemeinsam durchläuft.
    enum Form: CaseIterable, CustomTestStringConvertible {
        case stream, directory
        var testDescription: String { self == .stream ? "Stream" : "Verzeichnis" }
    }

    private struct Bed {
        let container: ModelContainer
        let repo: FavoriteRepository
        let sourceID = UUID()
        let form: Form

        init(_ form: Form, withSource: Bool = true) throws {
            container = try ModelContainerFactory.makeInMemoryContainer()
            repo = FavoriteRepository.make(modelContainer: container)
            self.form = form
            if withSource { try seedSource(sourceID: sourceID, in: container) }
        }

        @discardableResult
        func set(_ favorite: Bool, accept: @Sendable () -> Bool = { true }) async throws -> FavoriteRepository.SetOutcome {
            switch form {
            case .stream:
                try await repo.setFavorite(channelStreamID: "42", sourceID: sourceID, kind: .vod, favorite: favorite, accept: accept)
            case .directory:
                try await repo.setSeriesFavorite(sourceID: sourceID, groupTitle: "G", seriesKey: "k", favorite: favorite, accept: accept)
            }
        }

        func insertRow() throws {
            let context = ModelContext(container)
            switch form {
            case .stream: context.insert(FavoriteChannel(channelStreamID: "42", sourceID: sourceID, kind: .vod))
            case .directory:
                context.insert(FavoriteChannel(channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: "k", seriesGroupTitle: "G"))
            }
            try context.save()
        }

        func rows() throws -> [FavoriteChannel] { try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()) }
    }

    /// Überlappendes Doppel-Entfernen: Beide Aufträge starten vor dem ersten Schreiben; die Zeile bleibt weg. Rot: `setFavorite` durch den
    /// Umschalter ersetzen (der zweite legt die Zeile wieder an).
    @Test(arguments: Form.allCases)
    func overlappingDoubleRemoveKeepsTheRowGone(form: Form) async throws {
        let bed = try Bed(form)
        try bed.insertRow()
        async let first = bed.set(false)
        async let second = bed.set(false)
        let outcomes = try await [first, second]
        #expect(try bed.rows().isEmpty)
        #expect(outcomes.filter { $0 == .applied }.count == 1 && outcomes.filter { $0 == .unchanged }.count == 1)
    }

    /// Überlappendes Doppel-Hinzufügen: genau eine Zeile. Rot: wie oben (der zweite entfernte die neue Zeile).
    @Test(arguments: Form.allCases)
    func overlappingDoubleAddKeepsExactlyOneRow(form: Form) async throws {
        let bed = try Bed(form)
        async let first = bed.set(true)
        async let second = bed.set(true)
        let outcomes = try await [first, second]
        #expect(try bed.rows().count == 1)
        #expect(outcomes.filter { $0 == .applied }.count == 1 && outcomes.filter { $0 == .unchanged }.count == 1)
    }

    /// Bereits erreichter Zustand: nichts wird geschrieben (Zeile und Zeitstempel bleiben, nichts entsteht).
    @Test(arguments: Form.allCases)
    func anAlreadyReachedStateWritesNothing(form: Form) async throws {
        let bed = try Bed(form)
        #expect(try await bed.set(false) == .unchanged)
        #expect(try bed.rows().isEmpty)
        #expect(try await bed.set(true) == .applied)
        let before = try bed.rows().map { ($0.id, $0.addedAt) }
        #expect(try await bed.set(true) == .unchanged)
        let after = try bed.rows().map { ($0.id, $0.addedAt) }
        #expect(before.count == 1 && after.count == 1 && before[0].0 == after[0].0 && before[0].1 == after[0].1)
    }

    /// Entfernen räumt alle Duplikate (CloudKit) in einem Schritt.
    @Test(arguments: Form.allCases)
    func removingClearsEveryDuplicate(form: Form) async throws {
        let bed = try Bed(form)
        try bed.insertRow()
        try bed.insertRow()
        #expect(try await bed.set(false) == .applied)
        #expect(try bed.rows().isEmpty)
    }

    /// Annahmepunkt: Lehnt er ab (Besuch beendet, Abbruch), wird in keiner Richtung etwas geschrieben. Rot: den Annahmepunkt entfernen.
    @Test(arguments: Form.allCases)
    func theAcceptancePointDeclinesWithoutWriting(form: Form) async throws {
        let bed = try Bed(form)
        #expect(try await bed.set(true, accept: { false }) == .declined)
        #expect(try bed.rows().isEmpty)
        try bed.insertRow()
        #expect(try await bed.set(false, accept: { false }) == .declined)
        #expect(try bed.rows().count == 1)
    }

    /// Lebensdauer (wie `toggle`): Das Anlegen für eine gelöschte Quelle wirft `sourceRemoved` und lässt nichts liegen; das Entfernen ist erlaubt.
    @Test(arguments: Form.allCases)
    func addingForARemovedSourceThrowsAndRemovingIsAllowed(form: Form) async throws {
        let bed = try Bed(form, withSource: false)
        await #expect(throws: ImportError.self) { try await bed.set(true) }
        #expect(try bed.rows().isEmpty)
        #expect(try await bed.set(false) == .unchanged)
    }

    /// Reset (wie `toggle`): Während eines Resets lehnt das Speichern ab, und die Zeile bleibt nicht liegen. Rot: `saveUnlessResetting` durch
    /// `save` ersetzen.
    @Test(arguments: Form.allCases)
    func aResetInProgressRefusesAndLeavesNothing(form: Form) async throws {
        let bed = try Bed(form)
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { try await bed.set(true) }
        }
        #expect(try bed.rows().isEmpty)
        try bed.insertRow()
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { try await bed.set(false) }
        }
        #expect(try bed.rows().count == 1, "die Löschung wurde zurückgerollt")
    }
}
