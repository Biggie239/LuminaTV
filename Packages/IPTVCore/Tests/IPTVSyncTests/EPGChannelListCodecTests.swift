import Testing
import Foundation
@testable import IPTVSync

/// **Die Kennungsliste als reine Werttypen** (B-905 Stufe 2, Plan §21.2, §21.12): Prüfwert,
/// Kodierer, Leser mit Validierung und Sammler. Kein Store, keine Abfrage.
@Suite struct EPGChannelListCodecTests {
    private func date(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    private func list(from collector: EPGChannelListCollector) throws -> EPGChannelList {
        let payload = try #require(collector.payload())
        return try #require(EPGChannelList(
            formatVersion: payload.formatVersion, entryCount: payload.entryCount, entries: payload.entries
        ))
    }

    /// 16 Byte, little-endian: erst der Prüfwert, dann das Ende als Double-Bitmuster.
    private func entry(hash: UInt64, end: Double) -> Data {
        var data = Data()
        withUnsafeBytes(of: hash.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: end.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    // MARK: - Prüfwert

    /// Fester Vektor: FNV-1a-64 (Referenzwerte der Spezifikation). Ändert sich der Wert, passt eine
    /// gespeicherte Liste nicht mehr zum Leser.
    @Test func theHashMatchesTheFixedFNV1a64Vectors() {
        #expect(EPGChannelListHash.value(of: "") == 0xcbf2_9ce4_8422_2325)
        #expect(EPGChannelListHash.value(of: "a") == 0xaf63_dc4c_8601_ec8c)
        #expect(EPGChannelListHash.value(of: "foobar") == 0x8594_4171_f739_67e8)
    }

    /// C31: NFC und NFD derselben Kennung ergeben denselben Prüfwert; ein anderes Zeichen nicht.
    @Test func theHashIsComputedOverTheNFCForm() {
        let nfc = "caf\u{00E9}.fr"
        let nfd = "cafe\u{0301}.fr"
        #expect(Array(nfc.utf8) != Array(nfd.utf8))
        #expect(EPGChannelListHash.value(of: nfc) == EPGChannelListHash.value(of: nfd))
        #expect(EPGChannelListHash.value(of: nfc) != EPGChannelListHash.value(of: "cafe.fr"))
        // Groß und klein sind verschiedene Kennungen (die Kanonisierung geschieht vor dem Prüfwert).
        #expect(EPGChannelListHash.value(of: "ARD") != EPGChannelListHash.value(of: "ard"))
    }

    // MARK: - Kodierer und Leser

    @Test func theEncodedBytesAreSixteenPerEntryLittleEndianAndSorted() throws {
        var collector = EPGChannelListCollector()
        collector.note("a", stop: date(1))
        let payload = try #require(collector.payload())
        #expect(payload.formatVersion == 1 && payload.entryCount == 1)
        #expect(Array(payload.entries) == [0x8c, 0xec, 0x01, 0x86, 0x4c, 0xdc, 0x63, 0xaf, 0, 0, 0, 0, 0, 0, 0xf0, 0x3f])

        var several = EPGChannelListCollector()
        for id in ["z", "a", "m", "b", "q"] { several.note(id, stop: date(5)) }
        let bytes = try #require(several.payload()).entries
        #expect(bytes.count == 5 * 16)
        let hashes = stride(from: 0, to: bytes.count, by: 16).map { offset in
            bytes[offset..<offset + 8].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        }
        #expect(hashes == hashes.sorted())
    }

    @Test func theRoundTripAnswersForEveryNotedIdentifier() throws {
        var collector = EPGChannelListCollector()
        let ids = (0..<500).map { "sender-\($0).de" }
        for (index, id) in ids.enumerated() { collector.note(id, stop: date(Double(1_000 + index))) }
        let reader = try list(from: collector)
        #expect(reader.entryCount == 500)
        for (index, id) in ids.enumerated() {
            #expect(reader.mayHaveRows(id, after: date(Double(1_000 + index) - 1)))
            #expect(!reader.mayHaveRows(id, after: date(Double(1_000 + index) + 1)))
        }
        #expect(!reader.mayHaveRows("unbekannt.de", after: date(0)))
    }

    /// Grenzgleichheit: Ende == Grenze ergibt „nein" — die Sendungsabfrage verlangt `stop > Grenze`.
    @Test func anEndEqualToTheBoundaryIsNo() throws {
        var collector = EPGChannelListCollector()
        collector.note("ard.de", stop: date(2_000))
        let reader = try list(from: collector)
        #expect(!reader.mayHaveRows("ard.de", after: date(2_000)))
        #expect(reader.mayHaveRows("ard.de", after: date(2_000).addingTimeInterval(-0.001)))
        #expect(!reader.mayHaveRows("ard.de", after: date(2_000).addingTimeInterval(0.001)))
    }

    @Test func aNonFiniteBoundaryNeverProvesNo() throws {
        var collector = EPGChannelListCollector()
        collector.note("ard.de", stop: date(2_000))
        let reader = try list(from: collector)
        #expect(reader.mayHaveRows("ard.de", after: date(.nan)))
    }

    // MARK: - Validierung (§21.12): jede Verletzung heißt „keine Liste"

    @Test func anEmptyListIsValidAndAnswersNoForEverything() throws {
        let reader = try #require(EPGChannelList(formatVersion: 1, entryCount: 0, entries: Data()))
        #expect(!reader.mayHaveRows("ard.de", after: date(0)))
        #expect(try list(from: EPGChannelListCollector()).entryCount == 0)
    }

    @Test func aWrongLengthIsNoList() {
        let good = entry(hash: 1, end: 10) + entry(hash: 2, end: 10)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: good) != nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: good.dropLast()) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: good + Data([0])) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 1, entries: good) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 3, entries: good) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 0, entries: good) == nil)
    }

    @Test func anUnknownFormatVersionIsNoList() {
        let data = entry(hash: 1, end: 10)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 1, entries: data) != nil)
        #expect(EPGChannelList(formatVersion: 0, entryCount: 1, entries: data) == nil)
        #expect(EPGChannelList(formatVersion: 2, entryCount: 1, entries: data) == nil)
    }

    @Test func aCountOutsideZeroToTwentyThousandIsNoList() {
        #expect(EPGChannelList(formatVersion: 1, entryCount: -1, entries: Data()) == nil)
        let tooMany = EPGChannelListPayload.entryLimit + 1
        let data = Data((0..<tooMany).flatMap { entry(hash: UInt64($0), end: 1) })
        #expect(EPGChannelList(formatVersion: 1, entryCount: tooMany, entries: data) == nil)
        let exactly = Data((0..<EPGChannelListPayload.entryLimit).flatMap { entry(hash: UInt64($0), end: 1) })
        #expect(EPGChannelList(formatVersion: 1, entryCount: EPGChannelListPayload.entryLimit, entries: exactly) != nil)
    }

    /// Gleich lang, aber strukturell ungültig: falsche Reihenfolge und Duplikat.
    @Test func anUnsortedOrDuplicatedHashSequenceIsNoList() {
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: entry(hash: 5, end: 1) + entry(hash: 3, end: 1)) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: entry(hash: 5, end: 1) + entry(hash: 5, end: 2)) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 3, entries: entry(hash: 1, end: 1) + entry(hash: 5, end: 1) + entry(hash: 4, end: 1)) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: entry(hash: 3, end: 1) + entry(hash: 5, end: 1)) != nil)
    }

    @Test func aNonFiniteEndIsNoList() {
        #expect(EPGChannelList(formatVersion: 1, entryCount: 1, entries: entry(hash: 1, end: .nan)) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 1, entries: entry(hash: 1, end: .infinity)) == nil)
        #expect(EPGChannelList(formatVersion: 1, entryCount: 2, entries: entry(hash: 1, end: 3) + entry(hash: 2, end: -.infinity)) == nil)
    }

    // MARK: - Sammler

    /// Erzwungene Kollision: Zwei Kennungen, ein Prüfwert — der Eintrag trägt das spätere Ende,
    /// gleich in welcher Reihenfolge sie kamen.
    @Test func aForcedCollisionKeepsTheLaterEnd() throws {
        for order in [[100.0, 900.0], [900.0, 100.0]] {
            var collector = EPGChannelListCollector()
            collector.note(hash: 42, stop: date(order[0]))
            collector.note(hash: 42, stop: date(order[1]))
            #expect(collector.entryCount == 1)
            let payload = try #require(collector.payload())
            let reader = try #require(EPGChannelList(
                formatVersion: payload.formatVersion, entryCount: payload.entryCount, entries: payload.entries
            ))
            // Über die Rohbytes: Der Eintrag mit Prüfwert 42 trägt 900.
            let end = Double(bitPattern: payload.entries.suffix(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            #expect(end == 900)
            #expect(reader.entryCount == 1)
        }
    }

    /// Wiederholte Kennungen in wechselnder Zeitreihenfolge (auch der Schnellweg „wie zuvor"): je
    /// Kennung zählt das Maximum.
    @Test func repeatedIdentifiersInChangingTimeOrderKeepTheMaximum() throws {
        var collector = EPGChannelListCollector()
        let stops: [(String, Double)] = [
            ("a", 50), ("a", 90), ("a", 10), ("b", 20), ("a", 30), ("b", 70), ("b", 5), ("a", 80), ("b", 60)
        ]
        for (id, stop) in stops { collector.note(id, stop: date(stop)) }
        let reader = try list(from: collector)
        #expect(reader.mayHaveRows("a", after: date(89.5)) && !reader.mayHaveRows("a", after: date(90)))
        #expect(reader.mayHaveRows("b", after: date(69.5)) && !reader.mayHaveRows("b", after: date(70)))
    }

    @Test func theSameIdentifierInNFCAndNFDIsOneEntry() throws {
        var collector = EPGChannelListCollector()
        collector.note("caf\u{00E9}", stop: date(10))
        collector.note("cafe\u{0301}", stop: date(20))
        #expect(collector.entryCount == 1)
        let reader = try list(from: collector)
        #expect(reader.mayHaveRows("caf\u{00E9}", after: date(15)))
        #expect(reader.mayHaveRows("cafe\u{0301}", after: date(15)))
    }

    /// Ein nicht endliches Ende wird vergröbert (ja, nie ein falsches nein) und bleibt kodierbar.
    @Test func aNonFiniteStopIsCoarsenedToTheLargestFiniteValue() throws {
        var collector = EPGChannelListCollector()
        collector.note("a", stop: date(.nan))
        collector.note("b", stop: date(.infinity))
        let reader = try list(from: collector)
        #expect(reader.mayHaveRows("a", after: date(1e12)))
        #expect(reader.mayHaveRows("b", after: date(1e12)))
    }

    /// Deckel: Der Überlauf ergibt „keine Liste" — nie eine gekürzte.
    @Test func theCapMakesNoListNeverATruncatedOne() {
        var collector = EPGChannelListCollector(limit: 3)
        for id in ["a", "b", "c"] { collector.note(id, stop: date(1)) }
        #expect(!collector.overflowed)
        #expect(collector.payload()?.entryCount == 3)
        // Eine bekannte Kennung zählt nie als Überlauf.
        collector.note("a", stop: date(2))
        #expect(!collector.overflowed)
        collector.note("d", stop: date(1))
        #expect(collector.overflowed)
        #expect(collector.payload() == nil)
        // Danach bleibt es dabei, auch für bekannte Kennungen.
        collector.note("a", stop: date(3))
        #expect(collector.overflowed && collector.payload() == nil && collector.entryCount == 0)
    }

    @Test func theProductionCapIsTwentyThousandAndExactlyTheCapStillMakesAList() {
        var collector = EPGChannelListCollector()
        #expect(collector.limit == 20_000)
        for index in 0..<20_000 { collector.note("k\(index)", stop: date(1)) }
        #expect(!collector.overflowed)
        #expect(collector.payload()?.entries.count == 20_000 * 16)
        collector.note("einer-zu-viel", stop: date(1))
        #expect(collector.overflowed)
    }

    /// Ein Sammler über mehrere Feeds ist derselbe Wert: Er wird nie zwischen Feeds neu angelegt, und
    /// die Liste enthält die Kennungen aller Feeds.
    @Test func oneCollectorAcrossSeveralFeedsMakesOneList() throws {
        var collector = EPGChannelListCollector()
        for id in ["feed1-a", "feed1-b", "feed1-a"] { collector.note(id, stop: date(10)) }
        for id in ["feed2-a", "feed1-b"] { collector.note(id, stop: date(99)) }
        let reader = try list(from: collector)
        #expect(reader.entryCount == 3)
        #expect(reader.mayHaveRows("feed2-a", after: date(50)))
        #expect(reader.mayHaveRows("feed1-b", after: date(50)))
        #expect(!reader.mayHaveRows("feed1-a", after: date(50)))
    }
}
