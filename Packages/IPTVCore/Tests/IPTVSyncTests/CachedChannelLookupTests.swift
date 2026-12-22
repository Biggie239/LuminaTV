import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für die Batch-Lookup-API (B-472): EINE `IN`-Abfrage statt N Punktabfragen für die
/// Dreifach-Filter-Form (streamID+sourceID+kind). Die API ist synchron auf dem Kontext des
/// Aufrufers — hier der MainActor-`mainContext` des In-Memory-Containers (derselbe Weg, den die
/// Home-Joins nehmen); die Aktor-Seite (`FavoriteChannelLookup`) deckt ihre Bestandssuite ab.
@Suite struct CachedChannelLookupTests {
    @Test @MainActor func findetNurAngefragteStreamIDs() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "a", name: "Film A", groupTitle: "G", kind: .vod),
            CachedChannelDTO(streamID: "b", name: "Film B", groupTitle: "G", kind: .vod),
            CachedChannelDTO(streamID: "c", name: "Film C", groupTitle: "G", kind: .vod)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["a", "c"], sourceID: sourceID, kind: .vod
        )

        #expect(Set(hits.map(\.streamID)) == ["a", "c"])
    }

    /// B-677: Die Downloads-Liste dekoriert bereits sichtbare Zeilen und braucht deshalb auch den
    /// Treffer aus einer anbieterseitig ausgeblendeten `##`-Gruppe. Ohne den Rohmodus verlöre
    /// ausgerechnet ein heruntergeladener Film aus so einer Gruppe sein Bild — der Standardweg
    /// bleibt davon unberührt und filtert weiter.
    @Test @MainActor func rohmodusLiefertAuchAusgeblendeteGruppen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "sichtbar", name: "Film A", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(
                streamID: "versteckt", name: "Film B", groupTitle: "##Intern", kind: .vod
            )
        ])

        let gefiltert = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["sichtbar", "versteckt"], sourceID: sourceID,
            kind: .vod
        )
        let roh = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["sichtbar", "versteckt"], sourceID: sourceID,
            kind: .vod, includingSourceHidden: true
        )

        #expect(Set(gefiltert.map(\.streamID)) == ["sichtbar"])
        #expect(Set(roh.map(\.streamID)) == ["sichtbar", "versteckt"])
    }

    @Test @MainActor func trenntKindsUndQuellen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        // Xtream-Nummernkreise: dieselbe streamID existiert als Live-Kanal UND Film —
        // und zusätzlich in einer zweiten Quelle.
        try await cache.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "42", name: "Kanal 42", groupTitle: nil, kind: .live)
        ])
        try await cache.replaceChannels(sourceID: sourceA, kind: .vod, [
            CachedChannelDTO(streamID: "42", name: "Film 42", groupTitle: nil, kind: .vod)
        ])
        try await cache.replaceChannels(sourceID: sourceB, kind: .vod, [
            CachedChannelDTO(streamID: "42", name: "Fremder Film 42", groupTitle: nil, kind: .vod)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["42"], sourceID: sourceA, kind: .vod
        )

        #expect(hits.map(\.name) == ["Film 42"])
    }

    @Test @MainActor func leereAnfrageLiefertLeer() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "x", name: "Kanal", groupTitle: nil, kind: .live)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: [], sourceID: sourceID, kind: .live
        )

        #expect(hits.isEmpty)
    }

    @Test @MainActor func verarbeitetAnfragenUeberDerTeilstueckGrenze() async throws {
        // Große Mengen laufen in 500er-Teilstücken statt als EIN
        // Riesen-IN-Statement — 600 IDs überqueren die Grenze und müssen VOLLSTÄNDIG
        // zurückkommen (schützt die Chunk-Schleife gegen Off-by-one/verlorene Reste).
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = (0..<600).map {
            CachedChannelDTO(streamID: "s\($0)", name: "Kanal \($0)", groupTitle: "G", kind: .live)
        }
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, dtos)

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: dtos.map(\.streamID), sourceID: sourceID, kind: .live
        )

        #expect(hits.count == 600)
    }

    @Test @MainActor func dedupliziertDoppelteAnfrageIDs() async throws {
        // Duplikat-IDs in der Anfrage (z. B. Entdecken-Fenster mit M3U-Duplikaten) dürfen
        // das Ergebnis nicht verdoppeln — `IN` bleibt ein Mengen-Test.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "a", name: "Film A", groupTitle: "G", kind: .vod)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["a", "a", "a"], sourceID: sourceID, kind: .vod
        )

        #expect(hits.count == 1)
    }

    @Test @MainActor func liefertAlleZeilenBeiDuplikatStreamID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // M3U-Duplikat: dieselbe Stream-URL (= streamID-Digest) in zwei Gruppen — Aufrufer
        // wie Home-Entdecken brauchen BEIDE Zeilen für die Gruppen-Präferenz.
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "dup", name: "Film", groupTitle: "Action", kind: .vod),
            CachedChannelDTO(streamID: "dup", name: "Film", groupTitle: "Drama", kind: .vod)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext, streamIDs: ["dup"], sourceID: sourceID, kind: .vod
        )

        #expect(hits.count == 2)
        #expect(Set(hits.compactMap(\.groupTitle)) == ["Action", "Drama"])
    }

    @Test @MainActor func filtertAnbieterAusblendungAuchBeiPunktLookup() async throws {
        // Favoriten, Weiterschauen und Home-Rails lösen gespeicherte IDs über diese API auf.
        // Deshalb darf ein Marker nicht nur Kategorien und Suche, sondern auch diesen Join
        // ausblenden. Ein einzelnes `#` bleibt dagegen ein regulärer Gruppenname.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "single", name: "Sichtbar", groupTitle: "# Editorial", kind: .vod),
            CachedChannelDTO(streamID: "two", name: "Versteckt", groupTitle: "## Provider", kind: .vod),
            CachedChannelDTO(streamID: "many", name: "Versteckt", groupTitle: "#### Provider", kind: .vod)
        ])

        let hits = CachedChannelLookup.withoutLock(
            in: container.mainContext,
            streamIDs: ["single", "two", "many"],
            sourceID: sourceID,
            kind: .vod
        )

        #expect(hits.map(\.streamID) == ["single"])
    }

    @Test @MainActor func rohmodusLiefertMarkierteTrefferNurAufExpliziteAnfrage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "visible", name: "Sichtbar", groupTitle: "# Serien", kind: .series),
            CachedChannelDTO(streamID: "hidden", name: "Ausgeblendet", groupTitle: "## Provider", kind: .series)
        ])

        let rawHits = CachedChannelLookup.withoutLock(
            in: container.mainContext,
            streamIDs: ["visible", "hidden"],
            sourceID: sourceID,
            kind: .series,
            includingSourceHidden: true
        )

        #expect(Set(rawHits.map(\.streamID)) == ["visible", "hidden"])
    }
}
