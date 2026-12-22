import SwiftData
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-5-2a (Plan §30.d TS4, TS7, TS8, TS10): Der Auftrag der Top-Shelf-Bühne (`topShelfOrder()`) auf der echten
/// Startseite im Host (`HomeBed`, Prüfnaht `HomeTitleListProbe`). Katalog: „Moonlit Platform“ in zwei Fassungen (a Frei,
/// b Movies EN, Kennung `t:1`) und „Quiet Orbit“ (c). Der Auftrag wird synchron aus der Test-Task gerufen; jede Aussage hängt
/// an Quittungen des Reihenbaus und an Zählern des Blocklaufs, nie an Wartezeiten. Alle Fixtures sind erfunden.
@MainActor
@Suite(.serialized) struct TopShelfOrderHostedTests {
    private func seed(_ bed: HomeBed, _ rows: [(String, Double)]) throws {
        for channel in try bed.container.mainContext.fetch(FetchDescriptor<CachedChannel>()) {
            channel.logoURL = "https://anbieter.example/\(channel.streamID).jpg"
        }
        for (id, seconds) in rows {
            let row = WatchProgress(streamID: id, sourceID: bed.sourceID, kind: .vod, positionSeconds: 10, durationSeconds: 100)
            row.updatedAt = Date(timeIntervalSince1970: seconds)
            bed.container.mainContext.insert(row)
        }
        try bed.container.mainContext.save()
    }

    private func streams(_ cards: [String]) -> [String] { cards.map { String($0.split(separator: "|").last ?? "") } }

    private func streams(_ cards: [HomeCard]) -> [String] { streams(cards.map(\.id)) }

    private func waitCards(_ bed: HomeBed, after index: Int, _ matches: ([String]) -> Bool) async -> HomeTitleListProbe.Rebuild? {
        var seen = index
        while let found = await bed.waitPublished(after: seen) {
            if matches(streams(found.continueCards)) { return found }
            guard let position = bed.rebuilds.indices.dropFirst(seen).first(where: { bed.rebuilds[$0].published }) else { return nil }
            seen = position + 1
        }
        return nil
    }

    /// Öffnet die Sitzung, sperrt die Kategorie „Movies EN“ (Fassung b) und lässt die Sitzung **offen**: Die Startseite zeigt
    /// dann b, die Bühne kennt keinen offenen Zustand.
    private func lockAndStayOpen(_ bed: HomeBed) async throws {
        let pin = try #require(ParentalPIN("1234"))
        #expect(await bed.parental.verify(pin) == .verified)
        #expect(await bed.parental.closeLock(
            group: HiddenGroupKey(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"), isRecognized: false
        ))
        #expect(await bed.parental.verify(pin) == .verified)
    }

    private struct Prepared {
        let bed: HomeBed
        let shown: HomeTitleListProbe.Rebuild
        let blocks: BlockRunCounter
    }

    private func prepare(
        gateOpen: Bool, pin: Bool = false, lockEN: Bool = false
    ) async throws -> Prepared {
        let bed = try await HomeBed(gateOpen: gateOpen, pin: pin)
        _ = try #require(await bed.waitPublished())
        if lockEN { try await lockAndStayOpen(bed) }
        let counter = BlockRunCounter()
        HomeTitleListProbe.hooks[bed.sceneID]?.continueBlockRun = { counter.hit() }
        let before = bed.rebuilds.count
        try seed(bed, [("b", 300), ("a", 200), ("c", 100)])
        let shown = try #require(await waitCards(bed, after: before) { !$0.isEmpty })
        return Prepared(bed: bed, shown: shown, blocks: counter)
    }

    /// TS4 (K9): Offene Sitzung, die gesperrte Fassung b ist die jüngere: Die Startseite zeigt b, der Auftrag der Bühne läuft
    /// unter dem Sperrstand der Bühne und trägt die freie Fassung a mit **ihrem** Fortschritt. Rot, wenn die Karten der
    /// Startseite benutzt werden.
    @Test func ts4TheStageUsesTheFreeVersionInAnOpenSession() async throws {
        let prepared = try await prepare(gateOpen: true, pin: true, lockEN: true)
        let (bed, shown, blocks) = (prepared.bed, prepared.shown, prepared.blocks)
        defer { bed.tearDown() }
        #expect(streams(shown.continueCards).contains("b"), "die Startseite zeigt die gesperrte, jüngere Fassung")
        let before = blocks.value
        let order = shown.topShelfOrder()
        #expect(streams(order.continueCards) == ["a", "c"])
        #expect(blocks.value == before + 1, "genau ein eigener Durchlauf")
        #expect(order.capture != nil)
        #expect(order.hiddenMark == [], "die Marke gehört zum Auftrag (hier: nichts ausgeblendet)")
        #expect(order.basis.continueCards.map(\.id) == shown.continueCards)
    }

    /// TS7: Tor zu: der Auftrag trägt die gezeigten Karten, keine Erfassung, keine Identität, kein eigener Durchlauf und
    /// kein Ankerabruf (Zählnaht 0). Rot, wenn der Durchlauf vor der Betriebsart läuft.
    @Test func ts7TheGateClosedGivesTheShownCardsAndNoWork() async throws {
        let prepared = try await prepare(gateOpen: false, pin: true, lockEN: true)
        let (bed, shown, blocks) = (prepared.bed, prepared.shown, prepared.blocks)
        defer { bed.tearDown() }
        let before = blocks.value
        let calls = bed.anchorCalls.count
        let order = shown.topShelfOrder()
        #expect(order.continueCards.map(\.id) == shown.continueCards)
        #expect(order.capture == nil)
        #expect(order.hiddenMark == nil)
        #expect(order.identities.isEmpty)
        #expect(blocks.value == before)
        #expect(bed.anchorCalls.count == calls)
    }

    /// TS8: Gleiche Sperrstände (ohne PIN): kein zweiter Durchlauf; es gelten die gezeigten Karten. Rot, wenn der Vergleich
    /// der Sperrstände fehlt.
    @Test func ts8EqualLockStatesNeedNoSecondPass() async throws {
        let prepared = try await prepare(gateOpen: true)
        let (bed, shown, blocks) = (prepared.bed, prepared.shown, prepared.blocks)
        defer { bed.tearDown() }
        let before = blocks.value
        let order = shown.topShelfOrder()
        #expect(order.continueCards.map(\.id) == shown.continueCards)
        #expect(blocks.value == before, "kein eigener Durchlauf")
        #expect(order.capture != nil, "in Betriebsart trägt der Auftrag die Erfassung")
    }

    /// TS10: Der eigene Durchlauf endet bei 10 **bühnentauglichen** Filmen (nicht erst bei 40) und zählt Titel ohne Bild nicht.
    /// Die zehn jüngsten Filme haben kein Bild; sie vertreten ihre Titel, stehen aber nicht im Auftrag, und die Karten kommen
    /// aus den zehn jüngsten **mit** Bild. Rot, wenn die Grenze fehlt (A13) oder das Bild-Kriterium (`accepts`) fehlt (A16).
    @Test func ts10TheOwnPassEndsAtTenFilmsWithAnImage() async throws {
        let bed = try await HomeBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        _ = try #require(await bed.waitPublished())
        let generation = try #require(try bed.container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first?.activeChannelGeneration(for: .vod))
        for index in 0..<30 {
            bed.container.mainContext.insert(CachedChannel(
                streamID: "f\(index)", name: "Film \(index)", groupTitle: "Frei", kind: .vod, sourceID: bed.sourceID,
                importOrder: 10 + index, generation: generation, titleKey: "u:\(index)"
            ))
        }
        try bed.container.mainContext.save()
        try await lockAndStayOpen(bed)
        let before = bed.rebuilds.count
        try seed(bed, (0..<30).map { ("f\($0)", Double(1_000 + $0)) } + [("c", 100)])
        let shown = try #require(await waitCards(bed, after: before) { $0.count > 10 })
        // Die zehn jüngsten (f20 bis f29) verlieren ihr Bild.
        let youngest = Set((20..<30).map { "f\($0)" })
        for channel in try bed.container.mainContext.fetch(FetchDescriptor<CachedChannel>()) where youngest.contains(channel.streamID) {
            channel.logoURL = nil
        }
        try bed.container.mainContext.save()
        let order = shown.topShelfOrder()
        #expect(streams(order.continueCards) == (10...19).reversed().map { "f\($0)" })
    }
}

/// Zählt Aufrufe einer Naht auf dem Hauptakteur.
@MainActor
private final class BlockRunCounter {
    private(set) var value = 0
    func hit() { value += 1 }
}
#endif
