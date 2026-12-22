import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-786 PR 3: Was ein Tippen auf eine Kategorie aus der Auswahl macht.
///
/// Die Regel liegt im Paket, weil iOS und tvOS getrennte Oberflächen haben, aber dasselbe
/// Verhalten zeigen müssen — zwei Kopien wären hier besonders leicht auseinandergelaufen.
@Suite struct DiscoverSelectionToggleTests {
    private func toggled(_ title: String?, _ selection: [String?], limit: Int = 3) -> [String?]? {
        DiscoverGroupSelectionToggle.toggled(title, in: selection, limit: limit)
    }

    private func canToggle(_ title: String?, _ selection: [String?], limit: Int = 3) -> Bool {
        DiscoverGroupSelectionToggle.canToggle(title, in: selection, limit: limit)
    }

    @Test func addsAtTheEndKeepingSelectionOrder() {
        #expect(toggled("C", ["A", "B"]) == ["A", "B", "C"])
    }

    @Test func removesAnAlreadySelectedEntry() {
        #expect(toggled("A", ["A", "B"]) == ["B"])
    }

    /// Sonst wäre eine volle Auswahl eine Sackgasse: Man käme nie wieder unter die Höchstzahl.
    @Test func removingStaysPossibleAtTheLimit() {
        #expect(toggled("B", ["A", "B", "C"]) == ["A", "C"])
        #expect(canToggle("B", ["A", "B", "C"]))
    }

    /// Nutzerentscheid 2026-09-05: abblenden statt automatisch die älteste ersetzen — nichts soll
    /// unbeabsichtigt verschwinden. Die Funktion sagt das mit `nil`.
    @Test func addingBeyondTheLimitIsRefused() {
        #expect(toggled("D", ["A", "B", "C"]) == nil)
        #expect(!canToggle("D", ["A", "B", "C"]))
    }

    /// Alles abwählen ist erlaubt — „keine Kategorie" ist eine Entscheidung, kein Fehler.
    @Test func removingTheLastEntryYieldsAnEmptySelection() {
        #expect(toggled("A", ["A"]) == [])
    }

    /// Der `nil`-Bucket „Ohne Gruppe" ist ein regulärer Eintrag und muss sich genauso schalten
    /// lassen wie ein benannter — inklusive Abwählen.
    @Test func theNilBucketBehavesLikeAnyOtherEntry() {
        #expect(toggled(nil, ["A"]) == ["A", nil])
        #expect(toggled(nil, ["A", nil]) == ["A"])
    }

    /// `nil` und ein Eintrag namens „nil" dürfen sich nicht verwechseln.
    @Test func theNilBucketIsNotConfusedWithASimilarName() {
        #expect(toggled(nil, ["nil"]) == ["nil", nil])
    }

    @Test func togglingTwiceRestoresTheOriginalSelection() throws {
        let einmal = try #require(toggled("C", ["A", "B"]))
        #expect(toggled("C", einmal) == ["A", "B"])
    }

    @Test func aLimitOfOneBehavesLikeASingleChoice() {
        #expect(toggled("B", ["A"], limit: 1) == nil)
        #expect(toggled("A", ["A"], limit: 1) == [])
    }
}

/// B-786: **Mehrere Antipper hintereinander.**
///
/// Seit dem Umbau liest jedes Antippen die Auswahl frisch aus dem Speicher ab und schreibt nur
/// dorthin zurück. Diese Tests bilden die Kette ab, die die Oberfläche durchläuft — sie kann
/// bauartbedingt keinen veralteten Zwischenstand mehr sehen.
@Suite struct DiscoverSelectionRapidToggleTests {
    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private var available: [ChannelGroupSummary] {
        [group("A", count: 30), group("B", count: 20), group("C", count: 10), group(nil, count: 5)]
    }

    /// Bildet einen Antipper so ab, wie die Oberfläche ihn ausführt: neue Titel berechnen, dann
    /// den sichtbaren Zustand daraus fortschreiben.
    private func tap(_ title: String?, on selected: [ChannelGroupSummary]) -> [ChannelGroupSummary] {
        let titles = selected.map(\.groupTitle)
        guard let updated = DiscoverGroupSelectionToggle.toggled(title, in: titles) else {
            return selected
        }
        return DiscoverGroupSelectionResolver.groups(matching: updated, in: available)
    }

    /// Der gemeldete Fall: A antippen, sofort danach B. Ergebnis muss `[A, B]` sein — vorher
    /// wurde A dabei überschrieben.
    @Test func twoTapsBeforeAReloadKeepBoth() {
        let nachA = tap("A", on: [])
        let nachB = tap("B", on: nachA)

        #expect(nachB.map(\.groupTitle) == ["A", "B"])
    }

    @Test func threeTapsFillTheLimitInSelectionOrder() {
        var stand: [ChannelGroupSummary] = []
        for titel in ["C", "A", "B"] { stand = tap(titel, on: stand) }

        #expect(stand.map(\.groupTitle) == ["C", "A", "B"])
    }

    /// Ein vierter Antipper darf nichts verändern — auch nicht die Reihenfolge.
    @Test func aFourthTapChangesNothing() {
        var stand: [ChannelGroupSummary] = []
        for titel in ["A", "B", "C"] { stand = tap(titel, on: stand) }
        let danach = tap(nil, on: stand)

        #expect(danach.map(\.groupTitle) == ["A", "B", "C"])
    }

    /// Abwählen und danach etwas anderes hinzufügen darf den abgewählten Eintrag NICHT
    /// wiederbeleben.
    @Test func deselectingThenAddingDoesNotResurrectTheRemovedEntry() {
        var stand: [ChannelGroupSummary] = []
        for titel in ["A", "B"] { stand = tap(titel, on: stand) }
        stand = tap("A", on: stand)
        stand = tap("C", on: stand)

        #expect(stand.map(\.groupTitle) == ["B", "C"])
    }

    /// Alles abwählen bleibt leer — die Fortschreibung darf hier NICHT heilen, sonst käme die
    /// größte Gruppe zurück, obwohl der Nutzer sie gerade entfernt hat.
    @Test func deselectingEverythingStaysEmpty() {
        var stand: [ChannelGroupSummary] = []
        for titel in ["A", "B"] { stand = tap(titel, on: stand) }
        for titel in ["A", "B"] { stand = tap(titel, on: stand) }

        #expect(stand.isEmpty)
    }

    /// Der „Ohne Gruppe"-Eintrag verhält sich auch in schneller Folge wie jeder andere.
    @Test func theNilBucketSurvivesRapidToggling() {
        var stand: [ChannelGroupSummary] = []
        stand = tap(nil, on: stand)
        stand = tap("A", on: stand)

        #expect(stand.map(\.groupTitle) == [nil, "A"])
    }
}
