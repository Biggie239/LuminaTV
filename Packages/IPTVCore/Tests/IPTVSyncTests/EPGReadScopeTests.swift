import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// **Die Regeltabelle der Lesereihenfolge** (B-905, Plan §4.2) als Tabellentest der reinen Funktion
/// `EPGReadScope.resolve`. Jede Zeile baut eine Lage aus Werten und nennt die erwartete Fassung.
@Suite struct EPGReadScopeTests {

    /// Eine Zeile der Tabelle. Die Kennungen entstehen je Lauf neu; die Erwartung bezieht sich darauf.
    enum Row: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case gateClosedReadsOnlyTheOwnStore
        case untouchedReadsOwnStoreOverLegacyPath
        case ownStoreWithoutMarkerKeepsTheLegacyPath
        case providerExplicitlyOffHidesTheOwnStore
        case providerExplicitlyOnReadsTheOwnStore
        case adoptedSourceSwitchedOffHidesTheOwnStore
        case noVisibleReplacementKeepsOwnStore
        case visibleReplacementReplacesTheOwnStore
        case deletedAdoptedSourceKeepsTheOwnStore
        case effectiveSourcesFollowTheListOrder
        case sourceWithoutMarkerIsSkipped
        case adoptedSourceReadsPlaylistAsProxy
        case proxyNeedsCustomOrigin
        case proxyNeedsAMarker
        case switchedOffSourceIsSkipped
        case sixthSourceIsNotEffective
        case legacyFieldOfAnotherPlaylistComesLast
        case adoptedLegacyFieldIsNotReadTwice
        case legacyFieldNeedsCustomData
        case customDataWithoutSettingIsNotGlobal
        case activeLegacyFieldIsNoAdditionalStore
        case legacyFieldsCountTowardsTheCapOfFive
        case ownStoreDoesNotCountTowardsTheCap
        case aStoreIsReadOnlyOnce
        case hiddenOwnStoreIsReadStrictlyAsProxy
        case legacyFieldsAreOrderedByID

        var testDescription: String { rawValue }
    }

    @Test(arguments: Row.allCases)
    func ruleTable(_ row: Row) {
        let lage = Lage()
        let (input, expected) = lage.scenario(row)
        #expect(EPGReadScope.resolve(input) == EPGReadVersion(stores: expected), "\(row.rawValue)")
    }

    /// Strenge Bestände tragen immer einen Marker; generationslose Zeilen und Altpool gibt es nur über
    /// den eigenen Bestand (Regel 4, C1/C2).
    @Test func additionalStoresAreAlwaysStrictAndNeverWithoutMarker() {
        for row in Row.allCases {
            let lage = Lage()
            let version = EPGReadScope.resolve(lage.scenario(row).input)
            for store in version.stores where store.storeID != lage.playlist {
                guard case .strict = store.access else {
                    Issue.record("\(row.rawValue): zusätzlicher Bestand nicht streng")
                    continue
                }
            }
            #expect(Set(version.stores.map(\.storeID)).count == version.stores.count, "\(row.rawValue)")
            #expect(version.stores.filter { $0.storeID != lage.playlist }.count <= 5, "\(row.rawValue)")
        }
    }
}

// MARK: - Lagen

/// Baut Lagen aus Werten: Änderungszeilen, Marker und Marker-Altfelder.
private struct Lage {
    let playlist = UUID()
    let gA = UUID()
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    typealias Scenario = (input: EPGReadScopeInput, expected: [EPGReadStore])

    func own(_ generation: UUID?) -> EPGReadStore {
        EPGReadStore(storeID: playlist, access: .ownLegacy(generation: generation))
    }

    func strict(_ id: UUID, _ generation: UUID) -> EPGReadStore {
        EPGReadStore(storeID: id, access: .strict(generation: generation))
    }

    func create(_ id: UUID, sortIndex: Int, enabled: Bool = true) -> EPGChangeRow {
        EPGChangeRow(kind: .create, entryID: id, counter: 0, createdAt: t0, displayName: "Q", flag: enabled, sortIndex: sortIndex)
    }

    func adopt(_ id: UUID, from playlist: UUID, sortIndex: Int, enabled: Bool = true) -> EPGChangeRow {
        EPGChangeRow(
            kind: .adopt, entryID: id, counter: 0, createdAt: t0, displayName: "Ü", flag: enabled,
            sortIndex: sortIndex, legacyPlaylistSourceID: playlist
        )
    }

    func provider(_ playlist: UUID, _ on: Bool) -> EPGChangeRow {
        EPGChangeRow(kind: .providerEnabled, entryID: playlist, counter: 1, createdAt: t0, flag: on)
    }

    func delete(_ id: UUID) -> EPGChangeRow {
        EPGChangeRow(kind: .delete, entryID: id, counter: 1, createdAt: t0)
    }

    func input(
        gate: Bool = true, rows: [EPGChangeRow] = [], markers: [UUID: EPGStoreMarker] = [:],
        legacy: Set<UUID> = [], ownMarker: EPGStoreMarker? = nil
    ) -> EPGReadScopeInput {
        var all = markers
        all[playlist] = ownMarker ?? EPGStoreMarker(generation: gA, originIsCustom: false)
        return EPGReadScopeInput(
            activePlaylist: playlist, gateIsOpen: gate, settings: EPGSettings.fold(rows),
            markers: all, legacyFieldPlaylists: legacy
        )
    }

    static func custom(_ generation: UUID?) -> EPGStoreMarker { EPGStoreMarker(generation: generation, originIsCustom: true) }
    static func provider(_ generation: UUID?) -> EPGStoreMarker { EPGStoreMarker(generation: generation, originIsCustom: false) }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func scenario(_ row: EPGReadScopeTests.Row) -> Scenario {
        let (e1, e2, p1, p2) = (UUID(), UUID(), UUID(), UUID())
        let (g1, g2, gp1, gp2) = (UUID(), UUID(), UUID(), UUID())
        switch row {
        case .gateClosedReadsOnlyTheOwnStore:
            // Alles, was bei offenem Schalter zusätzlich gelesen würde — und der eigene Bestand wäre
            // sogar ausgeblendet (Anbieter aus).
            return (input(
                gate: false, rows: [create(e1, sortIndex: 0), provider(playlist, false)],
                markers: [e1: Self.provider(g1), p1: Self.custom(gp1)], legacy: [p1]
            ), [own(gA)])
        case .untouchedReadsOwnStoreOverLegacyPath:
            return (input(), [own(gA)])
        case .ownStoreWithoutMarkerKeepsTheLegacyPath:
            return (input(ownMarker: Self.provider(nil)), [own(nil)])
        case .providerExplicitlyOffHidesTheOwnStore:
            return (input(rows: [provider(playlist, false)]), [])
        case .providerExplicitlyOnReadsTheOwnStore:
            return (input(rows: [adopt(e1, from: playlist, sortIndex: 0, enabled: false), provider(playlist, true)]), [own(gA)])
        case .adoptedSourceSwitchedOffHidesTheOwnStore:
            return (input(rows: [adopt(e1, from: playlist, sortIndex: 0, enabled: false)]), [])
        case .noVisibleReplacementKeepsOwnStore:
            // Bestandsschutz (C3): E an, ohne eigenen Marker. Der eigene Bestand ist zugleich der
            // Stellvertreter von E — er wird trotzdem nur einmal gelesen, über den heutigen Pfad.
            return (input(rows: [adopt(e1, from: playlist, sortIndex: 0)], ownMarker: Self.custom(gA)), [own(gA)])
        case .visibleReplacementReplacesTheOwnStore:
            return (input(rows: [adopt(e1, from: playlist, sortIndex: 0)], markers: [e1: Self.provider(g1)]), [strict(e1, g1)])
        case .deletedAdoptedSourceKeepsTheOwnStore:
            return (input(rows: [adopt(e1, from: playlist, sortIndex: 0), delete(e1)], markers: [e1: Self.provider(g1)]), [own(gA)])
        case .effectiveSourcesFollowTheListOrder:
            return (input(
                rows: [create(e1, sortIndex: 1), create(e2, sortIndex: 0)],
                markers: [e1: Self.provider(g1), e2: Self.provider(g2)]
            ), [own(gA), strict(e2, g2), strict(e1, g1)])
        case .sourceWithoutMarkerIsSkipped:
            return (input(rows: [create(e1, sortIndex: 0)]), [own(gA)])
        case .adoptedSourceReadsPlaylistAsProxy:
            return (input(rows: [adopt(e1, from: p1, sortIndex: 0)], markers: [p1: Self.custom(gp1)]), [own(gA), strict(p1, gp1)])
        case .proxyNeedsCustomOrigin:
            return (input(rows: [adopt(e1, from: p1, sortIndex: 0)], markers: [p1: Self.provider(gp1)]), [own(gA)])
        case .proxyNeedsAMarker:
            return (input(rows: [adopt(e1, from: p1, sortIndex: 0)], markers: [p1: Self.custom(nil)]), [own(gA)])
        case .switchedOffSourceIsSkipped:
            return (input(rows: [create(e1, sortIndex: 0, enabled: false)], markers: [e1: Self.provider(g1)]), [own(gA)])
        case .sixthSourceIsNotEffective:
            return sixSources()
        case .legacyFieldOfAnotherPlaylistComesLast:
            return (input(
                rows: [create(e1, sortIndex: 0)], markers: [e1: Self.provider(g1), p1: Self.custom(gp1)], legacy: [p1]
            ), [own(gA), strict(e1, g1), strict(p1, gp1)])
        case .adoptedLegacyFieldIsNotReadTwice:
            // P1 ist übernommen; seine Quelle ist gelöscht. Regel 3 gilt nur für nicht übernommene Altfelder.
            return (input(rows: [adopt(e1, from: p1, sortIndex: 0), delete(e1)], markers: [p1: Self.custom(gp1)], legacy: [p1]), [own(gA)])
        case .legacyFieldNeedsCustomData:
            // C16: Die Einstellung allein genügt nicht — die sichtbaren Daten stammen vom Anbieter.
            return (input(markers: [p1: Self.provider(gp1)], legacy: [p1]), [own(gA)])
        case .customDataWithoutSettingIsNotGlobal:
            // C16/C17: Herkunft `custom` ohne Marker-Altfeld (etwa eine Adresse nur auf Apple TV).
            return (input(markers: [p1: Self.custom(gp1)]), [own(gA)])
        case .activeLegacyFieldIsNoAdditionalStore:
            return (input(legacy: [playlist], ownMarker: Self.custom(gA)), [own(gA)])
        case .legacyFieldsCountTowardsTheCapOfFive:
            return fiveSources(withLegacyField: true)
        case .ownStoreDoesNotCountTowardsTheCap:
            return fiveSources(withLegacyField: false)
        case .aStoreIsReadOnlyOnce:
            // Zwei übernommene Quellen derselben Playlist (vor PR 4 theoretisch möglich) und deren
            // Altfeld: P1 erscheint genau einmal.
            return (input(
                rows: [adopt(e1, from: p1, sortIndex: 0), adopt(e2, from: p1, sortIndex: 1)],
                markers: [p1: Self.custom(gp1)], legacy: [p1]
            ), [own(gA), strict(p1, gp1)])
        case .hiddenOwnStoreIsReadStrictlyAsProxy:
            return (input(
                rows: [adopt(e1, from: playlist, sortIndex: 0), provider(playlist, false)], ownMarker: Self.custom(gA)
            ), [strict(playlist, gA)])
        case .legacyFieldsAreOrderedByID:
            let ordered = [p1, p2].sorted(by: epgUUIDPrecedes)
            return (input(
                markers: [p1: Self.custom(gp1), p2: Self.custom(gp2)], legacy: [p2, p1]
            ), [own(gA)] + ordered.map { strict($0, $0 == p1 ? gp1 : gp2) })
        }
    }

    private func sixSources() -> Scenario {
        let ids = (0..<6).map { _ in UUID() }
        let generations = ids.map { _ in UUID() }
        let rows = ids.enumerated().map { create($1, sortIndex: $0) }
        let markers = Dictionary(uniqueKeysWithValues: zip(ids, generations.map { Self.provider($0) }))
        let expected = [own(gA)] + zip(ids, generations).prefix(5).map { strict($0, $1) }
        return (input(rows: rows, markers: markers), expected)
    }

    /// Fünf wirksame Quellen mit Marker, auf Wunsch plus ein Altfeld: Das Altfeld fällt weg, der
    /// eigene Bestand bleibt — sechs Bestände.
    private func fiveSources(withLegacyField: Bool) -> Scenario {
        let ids = (0..<5).map { _ in UUID() }
        let generations = ids.map { _ in UUID() }
        let legacy = UUID()
        var markers = Dictionary(uniqueKeysWithValues: zip(ids, generations.map { Self.provider($0) }))
        if withLegacyField { markers[legacy] = Self.custom(UUID()) }
        let rows = ids.enumerated().map { create($1, sortIndex: $0) }
        let expected = [own(gA)] + zip(ids, generations).map { strict($0, $1) }
        return (input(rows: rows, markers: markers, legacy: withLegacyField ? [legacy] : []), expected)
    }
}
