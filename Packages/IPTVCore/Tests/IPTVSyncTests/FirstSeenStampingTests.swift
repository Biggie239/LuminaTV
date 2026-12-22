import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Das „NEU"-Abzeichen für Playlisten ohne Einstelldatum** (B-708).
///
/// Eine M3U-Playlist sagt nicht, wann ein Titel eingestellt wurde. Was die App stattdessen weiß,
/// ist ihre eigene Beobachtung: Beim Aktualisieren liegen alter und neuer Bestand kurz
/// nebeneinander, und ein Titel, der vorher nicht da war, ist ein Zugang.
///
/// **Die drei Zusagen, um die es hier geht:** Der erste Import stempelt nichts (es gibt keinen
/// Vorbestand, gegen den „neu" etwas bedeuten könnte). Ein Zugang bekommt genau einen Stempel. Und
/// ein einmal gestempelter Titel behält seinen ursprünglichen Zeitpunkt über beliebig viele
/// weitere Aktualisierungen — sonst wäre nach dem dritten Import wieder alles neu.
@Suite struct FirstSeenStampingTests {

    /// Benannt statt als Tupel — drei Felder, und die Zuordnung soll an der Aufrufstelle
    /// lesbar bleiben.
    private struct Aufbau {
        let cache: ChannelCacheRepository
        let container: ModelContainer
        let sourceID: UUID
    }

    private func makeCache() throws -> Aufbau {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return Aufbau(
            cache: ChannelCacheRepository.make(modelContainer: container),
            container: container, sourceID: sourceID
        )
    }

    private func film(_ name: String) -> CachedChannelDTO {
        CachedChannelDTO(streamID: "s-\(name)", name: name, groupTitle: "Filme", kind: .vod)
    }

    /// Erst-Sichtungs-Zeitpunkte des sichtbaren Bestands, nach Titel.
    private func stamps(
        _ cache: ChannelCacheRepository, sourceID: UUID
    ) async throws -> [String: Date?] {
        let zeilen = try await cache.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 100
        )
        return Dictionary(uniqueKeysWithValues: zeilen.map { ($0.name, $0.firstSeenAt) })
    }

    /// **Der erste Import stempelt nichts.** Ohne Vorgängerbestand ist „neu" keine Aussage über
    /// die Playlist, sondern nur darüber, dass die App diese Quelle noch nie gesehen hat. Ein
    /// Abzeichen an jedem Titel wäre eine Behauptung, die niemand geprüft hat.
    @Test func theFirstImportMarksNothing() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-a"
        )
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt.count == 2)
        #expect(gestempelt.values.allSatisfy { $0 == nil })
    }

    /// **Nur der Zugang wird gestempelt.** Der zweite Import bringt einen Titel mehr — genau
    /// dieser trägt danach ein Datum, die beiden bekannten nicht.
    @Test func onlyTheNewTitleGetsAStamp() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-a"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Charlie"), film("Alpha"), film("Bravo")],
            playlistIdentity: "abdruck-a"
        )
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt["Alpha"] == .some(nil))
        #expect(gestempelt["Bravo"] == .some(nil))
        #expect(gestempelt["Charlie"].flatMap { $0 } != nil)
    }

    /// **Die zentrale Zusage: der Stempel überlebt.** Ohne den Übertrag bekäme derselbe Titel bei
    /// JEDEM Aktualisieren einen frischen Zeitpunkt und trüge das Abzeichen für immer.
    @Test func anExistingStampSurvivesFurtherImports() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-a"
        )
        let nachZwei = try await stamps(cache, sourceID: sourceID)
        let ersterStempel = try #require(nachZwei["Bravo"].flatMap { $0 })

        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo"), film("Charlie")],
            playlistIdentity: "abdruck-a"
        )
        let nachDrei = try await stamps(cache, sourceID: sourceID)
        #expect(nachDrei["Bravo"].flatMap { $0 } == ersterStempel)
        #expect(nachDrei["Charlie"].flatMap { $0 } != nil)
        #expect(nachDrei["Alpha"] == .some(nil))
    }

    /// **Ein Playlist-Wechsel stempelt gar nichts.** Zeigt die Quelle auf eine andere Adresse, ist
    /// der bisherige Katalog der eines fremden Anbieters — dagegen verglichen wäre praktisch jeder
    /// Titel „neu", und der Nutzer sähe einen ganzen Katalog voller Abzeichen.
    @Test func switchingThePlaylistMarksNothing() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-b"
        )
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt.values.allSatisfy { $0 == nil })
    }

    /// Und der Import NACH dem Wechsel misst gegen die neue Grundlage — dort ist ein Zugang
    /// wieder ein Zugang.
    @Test func theImportAfterASwitchMeasuresAgainstTheNewBaseline() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Bravo")], playlistIdentity: "abdruck-b"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Bravo"), film("Charlie")], playlistIdentity: "abdruck-b"
        )
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt["Bravo"] == .some(nil))
        #expect(gestempelt["Charlie"].flatMap { $0 } != nil)
    }

    /// **Ohne Fingerabdruck kein Stempel.** Eine Bestandsinstallation hat noch keinen; „weiß ich
    /// nicht" darf nicht als „ist dieselbe Playlist" durchgehen.
    @Test func withoutAFingerprintNothingIsMarked() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(sourceID: sourceID, [film("Alpha")])
        try await cache.replaceChannels(sourceID: sourceID, [film("Alpha"), film("Bravo")])
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt.values.allSatisfy { $0 == nil })
    }

    /// **Xtream bleibt unberührt.** Dort liefert der Anbieter ein echtes Einstelldatum; ein
    /// Ersatz könnte es nur verschlechtern. Der kind-getrennte Schreibweg stempelt nie.
    @Test func theXtreamPathNeverStamps() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        let datiert = CachedChannelDTO(
            streamID: "x-1", name: "Alpha", groupTitle: "Filme", kind: .vod,
            providerAddedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [datiert])
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [datiert, film("Bravo")])
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt.count == 2)
        #expect(gestempelt.values.allSatisfy { $0 == nil })
    }

    /// **Ein abgebrochener Import lässt die bisherigen Stempel in Ruhe.** Er schwenkt nicht um;
    /// sichtbar bleibt der alte Bestand samt seiner Datumsangaben.
    @Test func anAbortedImportLeavesTheStampsAlone() async throws {
        let aufbau = try makeCache()
        let (cache, sourceID) = (aufbau.cache, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-a"
        )
        let vorher = try await stamps(cache, sourceID: sourceID)

        let abbruch = Task {
            try await cache.replaceChannels(
                sourceID: sourceID,
                [film("Alpha"), film("Bravo"), film("Charlie")],
                playlistIdentity: "abdruck-a", batchSize: 1
            )
        }
        abbruch.cancel()
        _ = try? await abbruch.value

        let nachher = try await stamps(cache, sourceID: sourceID)
        #expect(nachher["Bravo"].flatMap { $0 } == vorher["Bravo"].flatMap { $0 })
        #expect(nachher["Alpha"] == .some(nil))
    }

    /// Die Regel des Abzeichens selbst: Anbieterdatum gewinnt, sonst der eigene Zeitpunkt.
    @Test func theBadgeDatePrefersTheProvidersDate() {
        let anbieter = Date(timeIntervalSince1970: 1_700_000_000)
        let eigener = Date(timeIntervalSince1970: 1_600_000_000)
        let mitBeidem = CachedChannel(
            name: "Alpha", kind: .vod, providerAddedAt: anbieter, firstSeenAt: eigener
        )
        #expect(mitBeidem.newBadgeDate == anbieter)
        let nurEigener = CachedChannel(name: "Bravo", kind: .vod, firstSeenAt: eigener)
        #expect(nurEigener.newBadgeDate == eigener)
        let ohneBeides = CachedChannel(name: "Charlie", kind: .vod)
        #expect(ohneBeides.newBadgeDate == nil)
    }
}
