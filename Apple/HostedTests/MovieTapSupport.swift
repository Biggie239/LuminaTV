import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Der Aufbau der Tipp-Tests (B-908 P4d-1): Verdrahtungen, Fortschrittsstände und die echte Seite mit Prüfnaht.
enum MovieTapWiring: CaseIterable, CustomTestStringConvertible {
    case versioned, directPage, entryGateClosed, entryUserOff
    var testDescription: String { String(describing: self) }
}

extension DetailVersionWorld {
    func tapSnapshot(_ position: Double, id: String = "a") async throws -> WatchProgressSnapshot {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(WatchProgress(
            streamID: id, sourceID: sourceSnapshot.id, kind: .vod, positionSeconds: position, durationSeconds: 6_000
        ))
        try context.save()
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: id, sourceID: sourceSnapshot.id, kind: .vod)
        )
    }

    func tapForeign() async throws -> TitleStandReading {
        TitleStandReading(title: .foreign(try await tapSnapshot(2_400, id: "b")), ownSnapshot: nil)
    }

    func tapPage(
        _ script: MovieProgressScript, wiring: MovieTapWiring = .versioned,
        standReader: DetailVersionStandReader = DetailVersionStandReader(), model: ParentalControlModel? = nil
    ) throws -> DetailVersionHosted {
        let reader = DetailVersionDeckReader()
        provide(reader, ids: ["a", "b"])
        let visit = DetailVersionVisit(kind: .vod, gateOpen: wiring != .entryGateClosed, userEnabled: wiring != .entryUserOff)
        let hosted = try host(
            reader: reader, visit: visit, model: model, standReader: standReader, loading: script.loading,
            direct: wiring == .directPage
        )
        hosted.probe.recordsOnly = true
        return hosted
    }

    func pressTap(_ hosted: DetailVersionHosted) throws {
        let press = try #require(hosted.probe.primaryTap)
        press()
    }

    func tapReady(_ hosted: DetailVersionHosted) -> Bool { hosted.probe.starts.last?.enabled == true }
}
#endif
