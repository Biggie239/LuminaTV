import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die einmalige Migration alter Sendungs-Kennungen auf die kanonische Form (B-564), unter dem
/// Abbruchpunkt aus B-612 PR 3.
///
/// **Warum die Gruppierung zählt**: `EPGChannelID.normalized`
/// trimmt und faltet Groß-/Kleinschreibung — „Das.DE", „das.de " und „DAS.DE" landen alle auf
/// demselben Ziel. Der Lesepfad fragt die kanonische Kennung zuerst und weicht nur dann auf die
/// rohe aus, wenn die kanonische **vollständig** leer ist. Bleibt also auch nur eine Variante
/// unmigriert, während eine andere schon umgeschrieben ist, greift die Ausweichlogik nicht mehr —
/// der Sender zeigt ein lückenhaftes Programm. Die kanonische Kennung ist deshalb die Einheit, die
/// ganz oder gar nicht migriert sein muss.
@Suite struct LegacyProgrammeIDMigrationTests {
    private func programme(_ tvgID: String, at hour: Int) -> CachedProgrammeDTO {
        CachedProgrammeDTO(
            channelTvgID: tvgID, title: "Sendung \(hour)",
            start: Date(timeIntervalSince1970: TimeInterval(hour) * 3_600),
            stop: Date(timeIntervalSince1970: TimeInterval(hour + 1) * 3_600)
        )
    }

    /// **Alle Varianten einer kanonischen Kennung werden migriert, nicht nur eine.**
    ///
    /// Der Bestand trägt drei Schreibweisen desselben Senders. Nach der Migration darf keine davon
    /// mehr in ihrer rohen Form vorliegen — sonst wäre der Programmführer dieses Senders geteilt.
    @Test func alleSchreibweisenEinerKennungLandenAufDerKanonischen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let varianten = ["Das.DE", "DAS.DE", "das.de "]
        try await repo.replaceProgrammes(
            sourceID: sourceID,
            varianten.enumerated().map { programme($0.element, at: $0.offset) }
        )

        // Die Senderliste nennt dieselben drei Schreibweisen — sie löst die Migration aus.
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, varianten.enumerated().map {
            CachedChannelDTO(
                streamID: "s\($0.offset)", name: "Sender \($0.offset)", tvgID: $0.element,
                kind: .live
            )
        })

        let kennungen = try await repo.programmes(sourceID: sourceID).map(\.channelTvgID)
        #expect(kennungen.count == 3, "keine Sendung geht verloren")
        #expect(
            Set(kennungen) == ["das.de"],
            "alle drei Schreibweisen liegen danach auf der kanonischen Kennung"
        )
    }

    /// Gegenprobe: Kennungen, die bereits kanonisch sind, bleiben unangetastet — die Migration
    /// darf keine Arbeit erfinden.
    @Test func bereitsKanonischeKennungenBleibenUnveraendert() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceProgrammes(sourceID: sourceID, [programme("ard.de", at: 0)])
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "s0", name: "Das Erste", tvgID: "ard.de", kind: .live)
        ])

        #expect(try await repo.programmes(sourceID: sourceID).map(\.channelTvgID) == ["ard.de"])
    }
}
