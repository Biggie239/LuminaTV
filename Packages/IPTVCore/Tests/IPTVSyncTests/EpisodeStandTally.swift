import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Zählt die Prüfnähte des Folgenstand-Lesers (alle zählbar, ohne Wartezeit).
final class EpisodeStandTally: Sendable {
    private struct State {
        var progress = 0
        var lists: [String] = []
        var chunks: [Int] = []
        var identities = 0
        var members = 0
        var attempts = 0
        var markers = 0
    }

    private let state = Mutex(State())

    var progress: Int { state.withLock { $0.progress } }
    var lists: [String] { state.withLock { $0.lists } }
    var listCount: Int { state.withLock { $0.lists.count } }
    var chunks: [Int] { state.withLock { $0.chunks } }
    var identities: Int { state.withLock { $0.identities } }
    var members: Int { state.withLock { $0.members } }
    var attempts: Int { state.withLock { $0.attempts } }
    var markers: Int { state.withLock { $0.markers } }

    /// Die Prüfnaht; `generation` liest den Marker über den Zähler (Standard: fester Marker).
    func probe(
        generation: UUID? = nil, generationReader: ChannelFetch.GenerationReader? = nil,
        afterEvidence: (@Sendable () -> Void)? = nil
    ) -> ChannelCacheRepository.EpisodeStandProbe {
        var probe = ChannelCacheRepository.EpisodeStandProbe()
        var counted = generationReader
        if counted == nil, let fixed = generation {
            counted = { @Sendable [self] _, _ in
                state.withLock { $0.markers += 1 }
                return fixed
            }
        }
        probe.deck = .init(generationReader: counted, attemptStarted: { [self] in state.withLock { $0.attempts += 1 } })
        probe.progressFetched = { [self] in state.withLock { $0.progress += 1 } }
        probe.listRead = { [self] parent in state.withLock { $0.lists.append(parent) } }
        probe.catalogChunkRead = { [self] size in state.withLock { $0.chunks.append(size) } }
        probe.directoryIdentityRead = { [self] in state.withLock { $0.identities += 1 } }
        probe.memberAsked = { [self] in state.withLock { $0.members += 1 } }
        probe.afterEvidence = afterEvidence
        return probe
    }
}
