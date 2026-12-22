import Testing
import Foundation
@testable import IPTVSync

/// **Isolierte Kosten von Sammler und Kodierer** (B-905 PR 3b, Plan §21.6, §21.12) auf denselben
/// 300.000 Sendungen wie der Gesamtimport (`ImportCostFixture`, gruppiert und durchmischt), dazu die Größe
/// der Listenzeile und die Prüfung beim Lesen. Nur 3b (die Typen gibt es auf der Basis nicht).
///
/// `TEST_RUNNER_B905_READ_COST=1 TEST_RUNNER_B905_READ_COST_OUTPUT=<Datei> TEST_ONLY="IPTVSyncTests/ProgrammeChannelListCostTests"`
/// schreibt `<Datei>.collector`.
@Suite struct ProgrammeChannelListCostTests {
    typealias Engine = ReadCostEngine

    private static func range(_ values: [Double]) -> String {
        String(format: "%.1f [%.1f–%.1f]", Engine.median(values), values.min() ?? 0, values.max() ?? 0)
    }

    @Test(.enabled(if: ReadCostEngine.isEnabled))
    func collectorAndEncoderCosts() throws {
        let reps = Engine.reps
        var lines = ["B-905 PR 3b Sammler und Kodierer auf \(ImportCostFixture.total) Sendungen, \(reps) Wiederholungen, ms: Median [min–max]"]
        for (shape, shuffled) in [("gruppiert", false), ("durchmischt", true)] {
            let programmes = ImportCostFixture.programmes(shuffled: shuffled)
            var collect: [Double] = []
            var encode: [Double] = []
            var validate: [Double] = []
            var payload: EPGChannelListPayload?
            for round in 0...reps {
                var collector = EPGChannelListCollector()
                let clock = ContinuousClock()
                let start = clock.now
                for dto in programmes { collector.note(dto.channelTvgID, stop: dto.stop) }
                let collected = clock.now
                let encoded = try #require(collector.payload())
                let finished = clock.now
                let reader = EPGChannelList(
                    formatVersion: encoded.formatVersion, entryCount: encoded.entryCount, entries: encoded.entries
                )
                let validated = clock.now
                #expect(reader != nil)
                payload = encoded
                if round > 0 {   // Runde 0: Anlauf, ungezählt
                    collect.append(Self.ms(start.duration(to: collected)))
                    encode.append(Self.ms(collected.duration(to: finished)))
                    validate.append(Self.ms(finished.duration(to: validated)))
                }
            }
            let shape16 = try #require(payload)
            #expect(shape16.entryCount == ImportCostFixture.channels)
            lines.append(
                "\(shape): Sammeln \(Self.range(collect)) ms, Kodieren \(Self.range(encode)) ms, Prüfung beim Lesen \(Self.range(validate)) ms; "
                    + "Listenzeile \(shape16.entryCount) Einträge, \(shape16.entries.count) Byte"
            )
        }
        try Engine.write(lines, to: Engine.outputPath(".collector"), title: "B905-SAMMLER")
    }

    private static func ms(_ span: Duration) -> Double {
        Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }
}
