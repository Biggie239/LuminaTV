import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-600 PR 2 — belegt, dass **jeder** Schreibweg auf den Programmführer durch das Tor geht.
///
/// **Warum diese Suite existiert.** Vorher klammerte der Importer genau einen Aufruf. Damit war ein
/// Auslöser gesperrt und nicht die Mutation — es gab zwei weitere Wege zu denselben Zeilen: den
/// Array-Weg des übersprungenen EPG-Imports und die Quellen-Löschung, die gar nicht über den
/// Importer läuft. Beide konnten die Staging-Zeilen eines laufenden Imports wegräumen, woraufhin der
/// Import auf eine unvollständig gewordene Generation umschwenkte: ein dauerhaft lückenhafter
/// Programmführer, der sauber aussieht.
///
/// **Warum das ohne Uhr prüfbar ist.** Das eigentliche Verschränken zweier Importe lässt sich nicht
/// deterministisch erzwingen. Geprüft wird deshalb die Zusage, aus der es folgt: Hält jemand das Tor
/// für eine Quelle, dann **wartet** der Schreibweg und lässt den Bestand bis zur Freigabe
/// unangetastet. Beobachtet wird über den Zustand des Tors, nicht über eine Frist.
///
/// **Frische `sourceID` je Test:** Das Tor ist je Quelle geschlüsselt, und die Schreibwege nutzen den
/// Prozess-Singleton. Verschiedene Quellen blockieren sich nie — die Suite ist damit auch bei
/// paralleler Testausführung unabhängig.
@Suite struct SourceWriteGateCoverageTests {
    private static let tvgID = "das.de"

    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    private func seedGuide(_ cache: ChannelCacheRepository, sourceID: UUID) async throws {
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: Self.tvgID, title: "Bestand",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
    }

    private func channelDTO(_ streamID: String, kind: ChannelKind) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: "Sender \(streamID)", groupTitle: "Gruppe", kind: kind,
            normalizedStreamKey: "key-\(streamID)"
        )
    }

    private func channelCount(in container: ModelContainer, sourceID: UUID) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    /// Zählt über einen **frischen** Kontext — ein vorher erzeugter sieht die Änderungen des
    /// Repository-Aktors nicht und lieferte veraltete Zahlen.
    private func rowCount(in container: ModelContainer, sourceID: UUID) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    /// Belegt für den Array-Weg (`skipEPGStage`): Solange ein anderer Schreiber das Tor hält, räumt er
    /// nichts weg. Ohne das Tor wäre genau dieser Aufruf der Weg, der einem laufenden Import die
    /// Staging-Zeilen unter den Füßen weglöscht.
    @Test func theArrayPathWaitsForTheGateBeforeClearingAnything() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID)
        #expect(try rowCount(in: container, sourceID: sourceID) == 1)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let clearing = Task { try await cache.replaceProgrammes(sourceID: sourceID, []) }
        await waitUntil("der Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }

        // Der entscheidende Moment: Der Räumer steht in der Schlange, der Bestand ist unberührt.
        #expect(
            try rowCount(in: container, sourceID: sourceID) == 1,
            "der Array-Weg darf nichts löschen, solange ein anderer Schreiber das Tor hält"
        )

        await holderMayFinish.open()
        try await holder.value
        try await clearing.value

        // Und nach der Freigabe tut er seine Arbeit vollständig.
        #expect(try rowCount(in: container, sourceID: sourceID) == 0)
        let marker = try ProgrammeFetch.activeGeneration(
            sourceID: sourceID, in: ModelContext(container)
        )
        // Inzwischen schwenkt auch dieser Weg auf eine FRISCHE Generation um, statt den
        // Marker auf `nil` zurückzusetzen — nur so können Markerwerte nie wiederkehren.
        #expect(marker != nil, "der Array-Weg schwenkt auf eine frische Generation um")
    }

    /// Dasselbe für die Quellen-Löschung — der Schreiber, der gar nicht über den Importer läuft und
    /// deshalb an einer Importer-seitigen Sperre grundsätzlich vorbeiliefe.
    @Test func sourceRemovalWaitsForTheGateBeforeDeletingAnything() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let removal = Task { try await cache.removeAll(sourceID: sourceID) }
        await waitUntil("der Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }

        #expect(
            try rowCount(in: container, sourceID: sourceID) == 1,
            "die Quellen-Löschung darf einem laufenden Import nichts wegräumen"
        )

        await holderMayFinish.open()
        try await holder.value
        try await removal.value

        #expect(try rowCount(in: container, sourceID: sourceID) == 0)
    }

    /// Der Zeitstempel-Schreiber war der **einzige ungetorte** Schreiber auf der
    /// Meta-Zeile — und damit die Lücke, durch die zwei Fenster je eine Zeile anlegen konnten.
    @Test func markingRefreshedWaitsForTheGate() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let marking = Task { try await cache.markRefreshed(sourceID: sourceID) }
        await waitUntil("der Zeitstempel-Schreiber steht in der Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }
        #expect(try await cache.lastRefreshed(sourceID: sourceID) == nil, "noch nichts geschrieben")

        await holderMayFinish.open()
        try await holder.value
        try await marking.value
        #expect(try await cache.lastRefreshed(sourceID: sourceID) != nil)
    }

    /// Die Lese-Nachprüfung vergleicht Markerwerte auf Gleichheit. Das trägt nur,
    /// solange ein Wert nie wiederkehrt — sonst wäre ein Hin-und-Zurück von „unverändert" nicht zu
    /// unterscheiden. Geprüft wird deshalb die Eigenschaft selbst, nicht das Rennen: Über eine Folge
    /// aus Schreibvorgängen ist jeder Marker neu, und nach dem ersten ist keiner mehr `nil`.
    @Test func markerValuesNeverRepeatAcrossWrites() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        var seen: [UUID?] = []

        func currentMarker() throws -> UUID? {
            try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: ModelContext(container))
        }

        seen.append(try currentMarker())            // vor allem: nie importiert
        try await seedGuide(cache, sourceID: sourceID)
        seen.append(try currentMarker())
        try await cache.replaceProgrammes(sourceID: sourceID, [])   // Skip-Pfad
        seen.append(try currentMarker())
        try await seedGuide(cache, sourceID: sourceID)
        seen.append(try currentMarker())

        // `seen[0]` statt `seen.first`: Letzteres ist ein doppelt optionaler Wert, und der Vergleich
        // gegen `nil` prüfte dann, ob das Array LEER ist — nicht, ob der erste Marker fehlt.
        #expect(seen[0] == nil, "vor dem ersten Schreibvorgang gibt es keinen Marker")
        let afterWrites = seen.dropFirst()
        #expect(afterWrites.allSatisfy { $0 != nil }, "nach dem ersten Schreibvorgang nie wieder nil")
        #expect(Set(afterWrites.compactMap { $0 }).count == afterWrites.count, "jeder Marker ist neu")
    }

    /// B-617 — die ungescopte Kanal-Ersetzung (M3U-Import). Ohne Tor löschen zwei gleichzeitige
    /// Importe derselben Quelle beide den Bestand und fügen beide ein; das Ergebnis ist eine
    /// Mischung aus zwei Playlist-Ständen.
    @Test func replacingChannelsWaitsForTheGate() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceChannels(sourceID: sourceID, [channelDTO("alt", kind: .live)])
        #expect(try channelCount(in: container, sourceID: sourceID) == 1)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let writing = Task {
            try await cache.replaceChannels(sourceID: sourceID, [
                channelDTO("neu1", kind: .live), channelDTO("neu2", kind: .live)
            ])
        }
        await waitUntil("der Kanal-Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }

        // Der entscheidende Moment: Er steht in der Schlange und hat noch nichts gelöscht.
        #expect(
            try channelCount(in: container, sourceID: sourceID) == 1,
            "der Kanal-Import darf nichts löschen, solange ein anderer Schreiber das Tor hält"
        )

        await holderMayFinish.open()
        try await holder.value
        try await writing.value

        #expect(try channelCount(in: container, sourceID: sourceID) == 2)
    }

    /// B-617 — dasselbe für die kind-getrennte Überladung (Xtream-Stufen).
    @Test func replacingChannelsOfOneKindWaitsForTheGate() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [channelDTO("alt", kind: .vod)])

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let writing = Task {
            try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [])
        }
        await waitUntil("der kind-getrennte Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }

        #expect(try channelCount(in: container, sourceID: sourceID) == 1)

        await holderMayFinish.open()
        try await holder.value
        try await writing.value

        #expect(try channelCount(in: container, sourceID: sourceID) == 0)
    }

    /// **Der eigentliche B-617-Fall**, so nah an der Wirklichkeit wie ohne Uhr möglich: zwei
    /// Repository-Instanzen auf demselben Store — das ist die iPad-Lage mit zwei Fenstern, jedes mit
    /// eigenem Controller und eigenem Repository. Beide ersetzen dieselbe Quelle gleichzeitig.
    ///
    /// Geprüft wird die **Nachbedingung**: Am Ende steht genau einer der beiden Playlist-Stände
    /// vollständig da — keine Mischung. Welcher gewinnt, ist offen und darf es sein.
    @Test func twoWindowsImportingTheSameSourceLeaveOneCompleteCatalogue() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let first = ChannelCacheRepository.make(modelContainer: container)
        let second = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let a = (1...20).map { channelDTO("a\($0)", kind: .live) }
        let b = (1...20).map { channelDTO("b\($0)", kind: .live) }

        async let writeA: Void = first.replaceChannels(sourceID: sourceID, a, batchSize: 3)
        async let writeB: Void = second.replaceChannels(sourceID: sourceID, b, batchSize: 3)
        _ = try await (writeA, writeB)

        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        let prefixes = Set(rows.map { String($0.streamID.prefix(1)) })
        #expect(rows.count == 20, "ein vollständiger Stand, nicht die Summe oder ein Rest")
        #expect(prefixes.count == 1, "und aus genau EINEM der beiden Läufe — keine Mischung")
    }

    /// Gegenprobe zum Zuschnitt: Das Tor ist je Quelle geschlüsselt. Ein Schreibweg auf Quelle B darf
    /// nicht warten, nur weil Quelle A gerade importiert wird — sonst hielte ein langer Import jede
    /// andere Quelle auf.
    @Test func aWriteToAnotherSourceDoesNotWait() async throws {
        let (cache, container) = try makeCache()
        let blockedSource = UUID()
        try seedSource(sourceID: blockedSource, in: container)
        let otherSource = UUID()
        try seedSource(sourceID: otherSource, in: container)
        try await seedGuide(cache, sourceID: otherSource)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: blockedSource) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        // Läuft durch, obwohl das Tor der anderen Quelle gehalten wird.
        try await cache.replaceProgrammes(sourceID: otherSource, [])
        #expect(try rowCount(in: container, sourceID: otherSource) == 0)

        await holderMayFinish.open()
        try await holder.value
    }
}
