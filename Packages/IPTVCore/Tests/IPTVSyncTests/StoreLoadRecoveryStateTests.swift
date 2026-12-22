import Testing
@testable import IPTVSync

/// B-871: Welche Knöpfe der Fehlerschirm in welchem Zustand anbietet.
struct StoreLoadRecoveryStateTests {
    private func failure(_ blame: StoreLoadBlame) -> StoreLoadFailure {
        StoreLoadFailure(blame: blame, domain: .swiftData, code: 1)
    }

    @Test func firstFailureOffersNoRebuild() {
        for blame in [StoreLoadBlame.local, .notLocal, .unknown] {
            let state = StoreLoadRecoveryState(initialFailure: failure(blame))
            #expect(!state.offersRebuild)
        }
    }

    @Test func rebuildAppearsAfterFailedRetryOnlyForLocalBlame() {
        var local = StoreLoadRecoveryState(initialFailure: failure(.local))
        local.recordFailedRetry(failure(.local))
        #expect(local.offersRebuild)
        #expect(local.failedRetries == 1)

        var notLocal = StoreLoadRecoveryState(initialFailure: failure(.notLocal))
        notLocal.recordFailedRetry(failure(.notLocal))
        #expect(!notLocal.offersRebuild)
        #expect(notLocal.showsUpdateHint)

        var unknown = StoreLoadRecoveryState(initialFailure: failure(.unknown))
        unknown.recordFailedRetry(failure(.unknown))
        #expect(!unknown.offersRebuild)
    }

    @Test func failedRebuildKeepsOfferWhileLocalAndDoesNotCountAsRetry() {
        var state = StoreLoadRecoveryState(initialFailure: failure(.local))
        state.recordFailedRetry(failure(.local))
        state.recordFailedRebuild(failure(.local))
        #expect(state.offersRebuild)
        #expect(state.lastRebuildFailed)
        #expect(state.failedRetries == 1)
        #expect(state.attempts == 3)
    }

    @Test func rebuildOfferDisappearsWhenFreshStoreOpensButLoadStillFails() {
        var state = StoreLoadRecoveryState(initialFailure: failure(.local))
        state.recordFailedRetry(failure(.local))
        state.recordFailedRebuild(failure(.notLocal))
        #expect(!state.offersRebuild)
        #expect(state.showsUpdateHint)
    }

    @Test func nextRetryClearsRebuildFailureFlag() {
        var state = StoreLoadRecoveryState(initialFailure: failure(.local))
        state.recordFailedRetry(failure(.local))
        state.recordFailedRebuild(failure(.local))
        state.recordFailedRetry(failure(.local))
        #expect(!state.lastRebuildFailed)
        #expect(state.failedRetries == 2)
    }
}
