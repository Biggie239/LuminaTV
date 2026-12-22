import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-600 PR 3 — mehrere Feeds in **eine** Generation mit **einem** Umschwenk, auf Repository-Ebene.
///
/// Die Feed-Schleife liegt im Repository, weil die Generation ausschließlich in
/// `withProgrammeGenerationSwap` entsteht — N Einzelaufrufe wären N Umschwenke und verletzten den
/// Produktentscheid „ein Umschwenk am Ende". Diese Suite belegt genau das, plus die
/// Dedup-Zusagen: erster Feed gewinnt je Kanal, leere Kennungen werden nie beansprucht, und der
/// Deckel der Kennungsmenge degradiert zu „Duplikate möglich", nie zu Datenverlust.
@Suite struct EPGMultiFeedStagingTests {
    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    private func writeXMLTV(_ xml: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-multifeed-test-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        return url
    }

    private func xmltv(_ programmes: [(channel: String, title: String)]) -> String {
        let body = programmes.enumerated().map { index, programme in
            """
              <programme start="202607011\(index)0000 +0200" stop="202607011\(index)3000 +0200" \
            channel="\(programme.channel)"><title>\(programme.title)</title></programme>
            """
        }.joined(separator: "\n")
        return "<tv>\n\(body)\n</tv>"
    }

    private func visibleTitles(_ cache: ChannelCacheRepository, sourceID: UUID) async throws -> Set<String> {
        Set(try await cache.programmes(sourceID: sourceID).map(\.title))
    }

    @Test func twoFeedsLandInOneGenerationWithOneSwap() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV(xmltv([("das.de", "Erster A"), ("das.de", "Erster B")]))
        let second = try writeXMLTV(xmltv([("zdf.de", "Zweiter A")]))
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        #expect(written == 3)
        #expect(try await visibleTitles(cache, sourceID: sourceID) == ["Erster A", "Erster B", "Zweiter A"])
        // EINE Generation für alles: Jede Zeile trägt denselben, gesetzten Marker — das ist der
        // beobachtbare Beweis für „ein Umschwenk", den ein Vorher/Nachher-Vergleich allein nicht
        // liefern könnte.
        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        let generations = Set(rows.map(\.generation))
        #expect(generations.count == 1)
        #expect(generations.first != nil)
    }

    /// Produktentscheid „erster Feed gewinnt": Kennt Feed 1 einen Kanal, fliegen alle Sendungen
    /// späterer Feeds für diesen Kanal — auch bei abweichender Schreibweise, weil die Kennung
    /// bereits kanonisch normalisiert im Datenobjekt ankommt.
    @Test func firstFeedWinsPerChannelIncludingCaseVariants() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV(xmltv([("das.de", "Gewinner")]))
        let second = try writeXMLTV(xmltv([("DAS.DE", "Verlierer"), ("zdf.de", "Neuer Kanal")]))
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        #expect(written == 2)
        #expect(try await visibleTitles(cache, sourceID: sourceID) == ["Gewinner", "Neuer Kanal"])
    }

    @Test func retentionDoesNotLetASecondFeedReplaceAnExpiredFirstFeedClaim() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let first = try writeXMLTV("""
        <tv>
          <programme start="20260701090000 +0200" stop="20260701100000 +0200" channel="das.de">
            <title>Alt aus Feed Eins</title>
          </programme>
        </tv>
        """)
        let second = try writeXMLTV("""
        <tv>
          <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="DAS.DE">
            <title>Aktuell aus Feed Zwei</title>
          </programme>
        </tv>
        """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second], retainingFrom: cutoff
        )

        #expect(written == 0)
        #expect(try await visibleTitles(cache, sourceID: sourceID).isEmpty)
    }

    /// Innerhalb DESSELBEN Feeds wird nie dedupliziert — ein Feed trägt naturgemäß viele Sendungen
    /// je Kanal.
    @Test func aFeedNeverDeduplicatesAgainstItself() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let only = try writeXMLTV(xmltv([("das.de", "A"), ("das.de", "B"), ("das.de", "C")]))
        defer { try? FileManager.default.removeItem(at: only) }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [only]
        )

        #expect(written == 3)
    }

    /// Leere Kennungen nimmt niemand in Besitz: Sonst blockierte eine einzige unzuordenbare Sendung
    /// in Feed 1 alle unzuordenbaren aller Folgefeeds.
    @Test func emptyChannelIDsAreNeverClaimed() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV(xmltv([("", "Unzuordenbar Eins")]))
        let second = try writeXMLTV(xmltv([("", "Unzuordenbar Zwei")]))
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        #expect(written == 2, "beide unzuordenbaren Sendungen bleiben erhalten")
    }

    /// Ein Parse-Fehler mitten in Feed 2 verwirft die GESAMTE Generation (Produktentscheid,
    /// Fußnote im Plan): „mit den erreichbaren umschwenken" gilt nur für Ausfälle VOR dem
    /// Schreiben. Der bestehende Programmführer bleibt vollständig sichtbar, keine Staging-Reste.
    @Test func aParseFailureInASecondFeedLeavesTheOldGuideIntact() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestand",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
        let first = try writeXMLTV(xmltv([("das.de", "Frisch")]))
        let second = try writeXMLTV("<tv><programme start=\"20260701120000 +0200\" channel=\"x\"><title>Kaputt")
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        await #expect(throws: (any Error).self) {
            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFromFeeds: [first, second]
            )
        }

        #expect(try await visibleTitles(cache, sourceID: sourceID) == ["Bestand"])
        let total = try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(total == 1, "keine Staging-Reste — der Fehlerpfad der Wirbelsäule hat geräumt")
    }

    /// Der Dedup-Deckel degradiert zu „Duplikate möglich", nie zu Datenverlust: Kennungen jenseits
    /// des Deckels werden nicht mehr beansprucht, ihre Sendungen aus späteren Feeds bleiben also
    /// stehen — verworfen wird nichts. Mini-Deckel injiziert; ein Test mit 50.000 Kennungen wäre
    /// nur langsam, nicht aussagekräftiger.
    @Test func dedupCapKeepsDataAndOnlyAllowsDuplicates() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Feed 1: Kennung a wird beansprucht (Deckel 1), b läuft über den Deckel.
        let first = try writeXMLTV(xmltv([("kanal-a.de", "A aus Eins"), ("kanal-b.de", "B aus Eins")]))
        // Feed 2: a ist beansprucht → fliegt; b wurde NICHT beansprucht → bleibt (Duplikat möglich).
        let second = try writeXMLTV(xmltv([("kanal-a.de", "A aus Zwei"), ("kanal-b.de", "B aus Zwei")]))
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second],
            batchSize: 2000, onBatch: nil, dedupChannelIDLimit: 1
        )

        #expect(written == 3)
        #expect(try await visibleTitles(cache, sourceID: sourceID) == ["A aus Eins", "B aus Eins", "B aus Zwei"])
    }

    /// **Zwischenspeichern ändert das Ergebnis nicht**.
    ///
    /// Die Zuordnungstabelle wird seither in Häppchen geschrieben statt in einem Zug — bis zum
    /// Deckel von 50.000 Namen lagen sonst alle Zeilen gleichzeitig ungespeichert im Kontext.
    /// Der Speichereffekt selbst ist nicht testbar; testbar ist, dass die Umstellung am Ergebnis
    /// nichts ändert. Zehn Namen bei Häppchengröße drei — das sind vier Speicherpunkte.
    @Test func batchingTheNameIndexDoesNotChangeTheResult() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let sender = (0..<10).map { index in
            """
            <channel id="k\(index)"><display-name>Sender \(index)</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="k\(index)"><title>Sendung \(index)</title></programme>
            """
        }.joined()
        let feed = try writeXMLTV("<tv>\(sender)</tv>")
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [feed], batchSize: 3
        )

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        // Jeder Name findet sein eigenes Programm — auch die, die an einer Häppchengrenze lagen.
        for index in 0..<10 {
            let ergebnis = try await store.nowNext(
                tvgID: "", channelNames: ["Sender \(index)"], sourceID: sourceID, at: zeitpunkt
            )
            #expect(ergebnis.now?.title == "Sendung \(index)")
        }
    }

    /// Und alle Zeilen tragen dieselbe Generation — zwischengespeichert wird nur, WANN geschrieben
    /// wird, nie unter welchem Marker.
    @Test func batchedNameRowsAllCarryOneGeneration() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let sender = (0..<5).map { index in
            """
            <channel id="g\(index)"><display-name>Gen \(index)</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="g\(index)"><title>Sendung \(index)</title></programme>
            """
        }.joined()
        let feed = try writeXMLTV("<tv>\(sender)</tv>")
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [feed], batchSize: 2
        )

        let context = ModelContext(container)
        let aktiv = try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: context)
        let zeilen = try context.fetch(FetchDescriptor<CachedEPGChannelName>())
        #expect(zeilen.count == 5)
        #expect(Set(zeilen.map(\.generation)) == [aktiv])
    }

    /// T4 (Nachtrag zur Arbeitsliste PR 3): Der Standardwert `epgOrigin: .unchanged` ist
    /// bisher nur eine Zusage im Doku-Kommentar — die bestehenden Keep-Tests treffen ausschließlich
    /// den Fehlerpfad, in dem gar nicht geschrieben wird. Dieser Test nimmt den ERFOLGREICHEN
    /// Streaming-Replace ohne `epgOrigin`-Argument — genau den Aufruf, den der Xtream-Pfad über
    /// `runEPGStage`/`writeEPGFeeds` benutzt — und belegt, dass eine zuvor gesetzte M3U-Herkunft
    /// dabei unangetastet bleibt.
    @Test func successfulStreamingReplaceWithDefaultOriginLeavesExistingOriginUntouched() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.setEPGOrigin("derived", sourceID: sourceID)

        let feed = try writeXMLTV(xmltv([("das.de", "Xtream-Sendung")]))
        defer { try? FileManager.default.removeItem(at: feed) }

        let written = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        #expect(written == 1)
        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(rows.first?.epgOriginRaw == "derived")
    }
}
