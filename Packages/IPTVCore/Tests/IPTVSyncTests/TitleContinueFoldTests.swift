import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P6-4a (Plan §30.d CW1–CW4, CW8–CW10): Die reine Faltung und der Plan der Weiterschauen-Reihe. Alle Werte sind
/// erfunden.
@Suite struct TitleContinueFoldTests {
    private func item(
        _ index: Int, _ state: TitleContinueFold.State = .open, key: String? = nil, kind: ChannelKind = .vod
    ) -> TitleContinueFold.Item {
        TitleContinueFold.Item(index: index, kind: kind, storedTitleKey: key, state: state)
    }

    private func cards(_ rows: [(identity: String?, state: TitleContinueFold.State)]) -> [Int] {
        var folder = TitleContinueFold.Folder()
        return rows.enumerated().compactMap { position, row in
            folder.take(identity: row.identity, state: row.state) ? position : nil
        }
    }

    /// CW1: Zwei offene Fassungen: die jüngere (erste) ist die Karte. Rot, wenn die ältere gilt.
    @Test func cw1TheYoungerOpenVersionIsTheCard() {
        #expect(cards([("t", .open), ("t", .open)]) == [0])
    }

    /// CW2: Die jüngste ist „fertig", eine ältere offen: Der Titel fehlt. Rot, wenn der Unterdrücker verworfen wird.
    @Test func cw2ADoneYoungestSuppressesTheOlderOpenVersion() {
        #expect(cards([("t", .done), ("t", .open)]).isEmpty)
    }

    /// CW3: Dasselbe für „entfernt“ (ebenfalls `done`); eine andere Identität bleibt unberührt.
    @Test func cw3ARemovedYoungestSuppressesOnlyItsOwnTitle() {
        #expect(cards([("t", .done), ("t", .open), ("u", .open)]) == [2])
    }

    /// CW4: Ohne Identität gilt je Zeile das heutige Verhalten: jede offene Zeile ist eine Karte, ein Unterdrücker nie.
    @Test func cw4WithoutAnIdentityEveryOpenRowIsACardAsToday() {
        #expect(cards([(nil, .open), (nil, .done), (nil, .open), ("t", .open), ("t", .open)]) == [0, 2, 3])
    }

    /// CW8: Not-Ventil: Nach `maxBlocks` Blöcken ist der Rest der `tail`. Rot, wenn das Ventil fehlt.
    @Test func cw8TheReliefValveCutsAfterTheMaxBlocks() {
        let items = (0..<25).map { item($0) }
        let plan = TitleContinueFold.walkPlan(items, blockSize: 5, maxBlocks: 3)
        #expect(plan.blocks == [Array(0..<5), Array(5..<10), Array(10..<15)])
        #expect(plan.tail == Array(15..<25))
        let whole = TitleContinueFold.walkPlan(items, blockSize: 5, maxBlocks: 5)
        #expect(whole.blocks.count == 5 && whole.tail.isEmpty)
    }

    /// CW9: Vorfilter: Ein Unterdrücker ohne mögliche ältere offene Zeile fehlt im Plan; eine offene Zeile mit leerer
    /// Kennung hält ihn. Rot, wenn die Prüfung „leer“ entfernt wird (der Unterdrücker fiele dann weg).
    @Test func cw9ASuppressorThatCannotSuppressIsNotInThePlan() {
        let strangers = [item(0, .done, key: "t"), item(1, key: "other")]
        #expect(TitleContinueFold.walkPlan(strangers, blockSize: 50, maxBlocks: 8).blocks == [[1]])
        let sameKey = [item(0, .done, key: "t"), item(1, key: "t")]
        #expect(TitleContinueFold.walkPlan(sameKey, blockSize: 50, maxBlocks: 8).blocks == [[0, 1]])
        let emptyKey = [item(0, .done, key: "t"), item(1, key: "")]
        #expect(TitleContinueFold.walkPlan(emptyKey, blockSize: 50, maxBlocks: 8).blocks == [[0, 1]])
        let noKey = [item(0, .done, key: "t"), item(1, key: nil)]
        #expect(TitleContinueFold.walkPlan(noKey, blockSize: 50, maxBlocks: 8).blocks == [[0, 1]])
        // Eine ältere offene Zeile **anderer Art** hält ihn nicht.
        let otherKind = [item(0, .done, key: "t"), item(1, key: "t", kind: .series)]
        #expect(TitleContinueFold.walkPlan(otherKind, blockSize: 50, maxBlocks: 8).blocks == [[1]])
        // Ein Unterdrücker ohne gespeicherte Kennung bleibt: Seine Identität kennt erst der Anker.
        let unknown = [item(0, .done, key: nil), item(1, key: "x")]
        #expect(TitleContinueFold.walkPlan(unknown, blockSize: 50, maxBlocks: 8).blocks == [[0, 1]])
    }

    /// CW10: Der Plan endet an der letzten offenen Zeile. Rot, wenn er bis zum Ende läuft. Ohne offene Zeile ist er leer.
    @Test func cw10ThePlanEndsAtTheLastOpenRow() {
        let items = [item(0), item(1, .done), item(2), item(3, .done), item(4, .done)]
        #expect(TitleContinueFold.walkPlan(items, blockSize: 50, maxBlocks: 8).blocks == [[0, 1, 2]])
        let onlyDone = [item(0, .done), item(1, .done)]
        let empty = TitleContinueFold.walkPlan(onlyDone, blockSize: 50, maxBlocks: 8)
        #expect(empty.blocks.isEmpty && empty.tail.isEmpty)
    }

    /// Die Indizes des Plans sind die der Eingabe (nicht der Platz im gefilterten Plan).
    @Test func theIndicesOfThePlanAreTheCallersIndices() {
        let items = [item(7, .done, key: "t"), item(9, key: "other"), item(12, key: "x")]
        #expect(TitleContinueFold.walkPlan(items, blockSize: 50, maxBlocks: 8).blocks == [[9, 12]])
    }

    /// CW-U (rein): Die Vereinigung gilt nur, wenn alle Kennungen gleich und nicht leer sind; eine Zeile ohne Kennung oder
    /// eine leere Liste ergibt keine. Rot: `nil` oder die Leere wird als Einigkeit gewertet.
    @Test func cwUTheUnionNeedsOneSharedNonEmptyKey() {
        #expect(TitleContinueFold.unified(parentKeys: ["t:1", "t:1"]) == "t:1")
        #expect(TitleContinueFold.unified(parentKeys: ["t:1", "t:2"]) == nil)
        #expect(TitleContinueFold.unified(parentKeys: ["t:1", nil]) == nil)
        #expect(TitleContinueFold.unified(parentKeys: [""]) == nil)
        #expect(TitleContinueFold.unified(parentKeys: []) == nil)
    }
}
