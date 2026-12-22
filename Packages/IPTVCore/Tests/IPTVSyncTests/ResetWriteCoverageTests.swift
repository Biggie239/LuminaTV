import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Der Stolperdraht für künftige Tabellen (B-728).
///
/// Diese Suite behauptet nicht, dass alle Schreibstellen getort sind — das kann niemand
/// beweisen, solange Zeilen auch über Beziehungs-Anhänge entstehen. Sie erzwingt etwas
/// Schwächeres und Prüfbares: dass **jeder Typ des Schemas ausdrücklich eingeordnet ist**.
/// Wer eine Tabelle hinzufügt, muss hier eine Entscheidung treffen, statt sie zu vergessen.
@Suite struct ResetWriteCoverageTests {
    private var schemaTypes: Set<ObjectIdentifier> {
        Set(
            (ModelContainerFactory.syncedTypes + ModelContainerFactory.localTypes)
                .map { ObjectIdentifier($0) }
        )
    }

    @Test func everySchemaTypeHasExactlyOneClassification() {
        #expect(ResetWriteCoverage.classifiedTypes == schemaTypes)
    }

    @Test func noTypeIsClassifiedTwice() {
        #expect(ResetWriteCoverage.byType.count == ResetWriteCoverage.classifiedTypes.count)
    }

    /// Die vier synchronisierten Typen mit Produktionsschreiber müssen am **getorten Trichter**
    /// hängen, nicht am Nachfegen: Ihre Wiederauferstehung reist über CloudKit auf jedes Gerät,
    /// und der Nachfege-Schritt erreicht ein Gerät nicht, das gerade offline ist.
    @Test func syncedTypesWithAWriterAreGatedAtTheFunnel() {
        let syncedIDs = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })
        for entry in ResetWriteCoverage.byType where syncedIDs.contains(entry.typeID) {
            switch entry.form {
            case .getorterTrichter, .keinSchreiber, .bewusstNichtGeloescht:
                continue
            case .startgetortUndGefegt(let owner):
                Issue.record(
                    "Ein synchronisierter Typ darf sich nicht auf das Nachfegen verlassen: \(owner)"
                )
            }
        }
    }

    /// B-743, Fallstrick 2 des Plans: `ResetSignal` fehlt in der Löschabdeckung **absichtlich**.
    ///
    /// Ohne diesen Test wäre das Fehlen von einem Vergessen nicht zu unterscheiden. Er prüft
    /// beide Richtungen: Der Typ ist eingeordnet, und zwar genau als bewusst nicht gelöscht —
    /// und er taucht in der Löschabdeckung nicht auf.
    @Test func resetSignalIsDeliberatelyExcludedFromDeletion() {
        let eintrag = ResetWriteCoverage.byType.first { $0.typeID == ObjectIdentifier(ResetSignal.self) }
        guard let eintrag else {
            Issue.record("ResetSignal ist gar nicht eingeordnet.")
            return
        }
        if case .bewusstNichtGeloescht = eintrag.form {
            // erwartet
        } else {
            Issue.record("ResetSignal muss als bewusst nicht gelöscht eingeordnet sein.")
        }

        #expect(!AppResetSyncedCoverage.deletionOrder.contains(ObjectIdentifier(ResetSignal.self)))
    }

    /// Die Umkehrung: Jeder ANDERE synchronisierte Typ muss in der Löschabdeckung stehen.
    /// Sonst bliebe eine neue synchronisierte Tabelle nach dem Reset einfach stehen.
    @Test func everyOtherSyncedTypeIsCoveredByDeletion() {
        let geloescht = Set(AppResetSyncedCoverage.deletionOrder)
        for typ in ModelContainerFactory.syncedTypes {
            let id = ObjectIdentifier(typ)
            if id == ObjectIdentifier(ResetSignal.self) { continue }
            #expect(geloescht.contains(id), "\(typ) wird vom Reset nicht gelöscht.")
        }
    }
}
