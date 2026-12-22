import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-599: Die Messung läuft im Produktivpfad und erbt dessen Speicherbudget. Eine unbegrenzt
/// wachsende Kennungs-Menge würde den zuvor speicherkonstanten Streaming-Import in einen
/// wachsenden verwandeln — auf der Apple TV ein Abschuss-Kandidat.
@Suite struct EPGImportDiagnosticsTests {
    private func programme(channel: String, stop: Date? = Date()) -> ParsedProgramme {
        ParsedProgramme(
            channelTvgID: channel, title: "T", description: nil, start: Date(), stop: stop
        )
    }

    @Test func distinctChannelIDsStayExactBelowTheLimit() {
        let diagnostics = EPGImportDiagnostics()
        for index in 0..<100 {
            diagnostics.record(programme(channel: "kanal-\(index)"))
        }
        #expect(diagnostics.channelIDHashes.count == 100)
        #expect(!diagnostics.channelIDSetTruncated)
    }

    /// Der Deckel darf nicht still greifen: Ohne das Flag sähe eine abgeschnittene Messung im
    /// Protokoll aus wie eine vollständige, und die Trefferzahl würde als exakt gelesen statt als
    /// Untergrenze.
    @Test func hittingTheLimitCapsTheSetAndMarksItTruncated() {
        let diagnostics = EPGImportDiagnostics()
        for index in 0...EPGImportDiagnostics.channelIDHashLimit {
            diagnostics.record(programme(channel: "kanal-\(index)"))
        }
        #expect(diagnostics.channelIDHashes.count == EPGImportDiagnostics.channelIDHashLimit)
        #expect(diagnostics.channelIDSetTruncated)
    }

    /// Wiederholte Kennungen wachsen nicht — nur verschiedene zählen gegen den Deckel.
    @Test func repeatedChannelIDsDoNotGrowTheSet() {
        let diagnostics = EPGImportDiagnostics()
        for _ in 0..<10_000 {
            diagnostics.record(programme(channel: "immer-derselbe"))
        }
        #expect(diagnostics.channelIDHashes.count == 1)
        #expect(!diagnostics.channelIDSetTruncated)
    }

    /// Der Deckel darf nur anschlagen, wenn wirklich eine NEUE Kennung verworfen wird. Bei genau
    /// erreichtem Deckel liefe sonst jede weitere Sendung einer bereits erfassten Kennung in den
    /// Abschneide-Zweig — die Markierung wäre fast immer gesetzt und die Messung damit verdorben.
    @Test func alreadyKnownIDsDoNotTriggerTruncationAtTheLimit() {
        let diagnostics = EPGImportDiagnostics()
        for index in 0..<EPGImportDiagnostics.channelIDHashLimit {
            diagnostics.record(programme(channel: "kanal-\(index)"))
        }
        #expect(!diagnostics.channelIDSetTruncated)

        // Weitere Sendungen bereits bekannter Kennungen — die Markierung muss aus bleiben.
        for index in 0..<500 {
            diagnostics.record(programme(channel: "kanal-\(index)"))
        }
        #expect(diagnostics.channelIDHashes.count == EPGImportDiagnostics.channelIDHashLimit)
        #expect(!diagnostics.channelIDSetTruncated)

        // Erst eine echte neue Kennung schlägt an.
        diagnostics.record(programme(channel: "eine-zu-viel"))
        #expect(diagnostics.channelIDSetTruncated)
    }

    /// Fehlende Endzeiten und leere Kennungen werden am GEPARSTEN Wert gezählt — nach der
    /// Abbildung wären beide nicht mehr von gültigen Werten zu unterscheiden.
    @Test func missingStopAndEmptyChannelIDAreCountedSeparately() {
        let diagnostics = EPGImportDiagnostics()
        diagnostics.record(programme(channel: "a", stop: nil))
        diagnostics.record(programme(channel: "   ", stop: Date()))
        #expect(diagnostics.stopMissingCount == 1)
        #expect(diagnostics.emptyChannelIDCount == 1)
        #expect(diagnostics.channelIDHashes.count == 1)
    }

    @Test func expiredProgrammesAreCountedSeparately() {
        let diagnostics = EPGImportDiagnostics()
        diagnostics.recordExpired()
        diagnostics.recordExpired()
        #expect(diagnostics.expiredCount == 2)
    }
}
