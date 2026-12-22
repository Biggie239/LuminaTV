import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Speicherschicht der Entdecken-Liste (B-786 Teil 1, PR 1).
@Suite struct DiscoverSelectionListPersistenceTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()
    private let otherSource = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "DiscoverSelectionListPersistenceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    // MARK: - Schlüssel

    @Test func listKeyIsDistinctFromSingleValueKeyAndScopedPerSourceAndKind() {
        let list = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod)
        let single = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: .vod)

        #expect(list.rawValue != single.rawValue)
        #expect(list.rawValue.hasPrefix("discoverGroupSelections."))
        #expect(list.rawValue != DiscoverGroupSelectionListStorageKey(
            sourceID: otherSource, kind: .vod
        ).rawValue)
        #expect(list.rawValue != DiscoverGroupSelectionListStorageKey(
            sourceID: sourceID, kind: .series
        ).rawValue)
    }

    /// Der Plural-Schlüssel muss vom quellenbezogenen Reset erfasst werden. Das Singular-Präfix
    /// endet auf einem Punkt und trifft ihn NICHT — deshalb steht dafür ein eigener Eintrag.
    @Test func listKeyIsCoveredBySourceScopedReset() {
        let list = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        #expect(SourceScopedDefaultsReset.matches(list))
        #expect(!list.hasPrefix("discoverGroupSelection."))
    }

    // MARK: - Round-Trip und die drei Zustände

    @Test func roundTripsListInOrder() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action", nil, "Doku"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Action", nil, "Doku"]))
    }

    @Test func missingKeyIsUnsetAndDiffersFromDeliberatelyEmpty() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .unset)

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: [], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: []))
    }

    @Test func isolatesSourcesAndKinds() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .series, defaults: defaults
        ) == .unset)
        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: otherSource, kind: .vod, defaults: defaults
        ) == .unset)
    }

    // MARK: - Read-through auf den alten Einzelwert

    @Test func readsLegacySingleValueAsOneElementList() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Klassiker", sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Klassiker"]))
    }

    /// Der `nil`-Bucket („Ohne Gruppe") ist ein echter Wert und muss die Brücke überleben.
    @Test func readsLegacyNilBucketAsOneElementList() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: nil, sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: [nil]))
    }

    @Test func newListWinsOverLegacySingleValue() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Alt", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Neu", "Neuer"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Neu", "Neuer"]))
    }

    /// Der Alt-Schlüssel wird bewusst nicht angefasst — ein älterer App-Stand muss ihn
    /// unverändert vorfinden.
    @Test func writingListLeavesLegacyKeyUntouched() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Alt", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Neu"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionPersistence.stored(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitle: "Alt"))
    }

    // MARK: - Kanonisierung: Dubletten und Deckel

    @Test func dropsDuplicatesKeepingFirstOccurrence() {
        #expect(DiscoverGroupSelectionListPersistence.canonicalized(
            ["Action", "Doku", "Action"], limit: 5
        ) == ["Action", "Doku"])
    }

    @Test func treatsNilAsARegularValueWhenDeduplicating() {
        #expect(DiscoverGroupSelectionListPersistence.canonicalized(
            [nil, "Action", nil], limit: 5
        ) == [nil, "Action"])
    }

    @Test func capsAtLimitWhenWriting() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["A", "B", "C", "D"], sourceID: sourceID, kind: .vod,
            limit: 3, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["A", "B", "C"]))
    }

    /// Der Deckel zählt Einträge NACH dem Entdoppeln — sonst kostete eine Dublette einen Platz.
    @Test func limitCountsAfterDeduplication() {
        #expect(DiscoverGroupSelectionListPersistence.canonicalized(
            ["A", "A", "B", "C"], limit: 3
        ) == ["A", "B", "C"])
    }

    @Test func defaultLimitIsThreePerKind() {
        #expect(DiscoverRailLimit.perKind == 3)
    }

    // MARK: - Revision

    @Test func bumpsRevisionOnlyOnRealChange() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListPersistence.revisionKey

        #expect(DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action"], sourceID: sourceID, kind: .vod, defaults: defaults
        ))
        let afterFirst = defaults.integer(forKey: key)
        #expect(afterFirst > 0)

        #expect(!DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action"], sourceID: sourceID, kind: .vod, defaults: defaults
        ))
        #expect(defaults.integer(forKey: key) == afterFirst)
    }

    /// Ein Schreiben, das nach der Kanonisierung auf denselben Stand hinausläuft, ist keine
    /// Änderung — sonst baute die Startseite bei jedem Öffnen der Einstellungen neu auf.
    @Test func canonicalizationCollapseIsNotAChange() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(!DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action", "Action"], sourceID: sourceID, kind: .vod, defaults: defaults
        ))
    }

    @Test func sharesRevisionKeyWithSingleValuePersistence() {
        #expect(DiscoverGroupSelectionListPersistence.revisionKey
            == DiscoverGroupSelectionPersistence.revisionKey)
    }

    // MARK: - Erster Eintrag (Follow-Default der Bühne)

    @Test func firstSelectionReturnsFirstEntry() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action", "Doku"], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.firstSelection(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitle: "Action"))
    }

    /// Bewusst leere Liste → `.unset`, damit die Bühne zurückfällt statt an einer Kategorie zu
    /// hängen, die es nicht gibt.
    @Test func firstSelectionOfDeliberatelyEmptyListIsUnset() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: [], sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.firstSelection(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .unset)
    }

    /// Solange nur der Alt-Wert existiert, liefert `firstSelection` exakt ihn — das ist die
    /// Grundlage der Zusage „PR 1 ändert kein App-Verhalten".
    @Test func firstSelectionMatchesLegacyValueBeforeAnyListWrite() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Klassiker", sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionListPersistence.firstSelection(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == DiscoverGroupSelectionPersistence.stored(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ))
    }

    @Test func firstSelectionIsUnsetWithoutAnyStoredValue() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverGroupSelectionListPersistence.firstSelection(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .unset)
    }

    // MARK: - Beschädigter Stand

    /// Eine unbekannte Formatversion darf NICHT als heutiges Format
    /// durchgehen — auch keine niedrigere. Es gibt keinen Decoder für Vorgängerfassungen, also
    /// wäre „version 0 ist schon in Ordnung" eine Zusage ohne Deckung.
    @Test func lowerUnknownFormatVersionFallsBackToLegacyValue() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Klassiker", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        defaults.set(Data(#"{"version":0,"entries":["Action"]}"#.utf8), forKey: key)

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Klassiker"]))
    }

    @Test func higherUnknownFormatVersionFallsBackToLegacyValue() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Klassiker", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        defaults.set(Data(#"{"version":99,"entries":["Action"]}"#.utf8), forKey: key)

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Klassiker"]))
    }

    /// Ohne Alt-Wert bleibt eine fremde Version schlicht „nie gewählt" — sie darf keinesfalls
    /// als bewusst leere Liste gelesen werden, sonst unterbliebe die Selbstheilung.
    @Test func unknownFormatVersionWithoutLegacyValueIsUnset() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        defaults.set(Data(#"{"version":0,"entries":["Action"]}"#.utf8), forKey: key)

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .unset)
    }

    /// Gegenprobe: Die aktuelle Version wird sehr wohl gelesen — sonst bewiesen die drei Tests
    /// oben nur, dass gar nichts mehr durchkommt.
    @Test func currentFormatVersionIsAccepted() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        defaults.set(Data(#"{"version":1,"entries":["Action"]}"#.utf8), forKey: key)

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Action"]))
    }

    @Test func unreadableStoredDataFallsBackToLegacyValue() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: .vod).rawValue

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Klassiker", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        defaults.set(Data("kein JSON".utf8), forKey: key)

        #expect(DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .selected(groupTitles: ["Klassiker"]))
    }
}
