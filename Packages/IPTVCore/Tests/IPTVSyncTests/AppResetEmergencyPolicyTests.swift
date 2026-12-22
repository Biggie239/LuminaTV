import Foundation
import Testing
@testable import IPTVSync

/// B-886: Die Policy leitet sich aus Scope und Lesbarkeit ab und läuft im Gleichschritt mit
/// `AppResetPlan`.
struct AppResetEmergencyPolicyTests {

    @Test(arguments: [
        (AppResetScope?.some(.ownLocal), true),
        (.some(.own(broadcastWipesDeviceState: false)), true),
        (.some(.own(broadcastWipesDeviceState: true)), true),
        (.some(.remoteFull(number: 3)), false),
        (.some(.remoteCleanup(number: 3)), false),
        (nil, false)
    ])
    func interruptedRunPolicyTable(scope: AppResetScope?, deletesPIN: Bool) {
        let policy = AppResetEmergencyPolicy.forInterruptedRun(scope: scope)
        #expect(policy.keepsCloudSyncDisabled)
        #expect(policy.deletesParentalControl == deletesPIN)
    }

    @Test(arguments: [
        AppResetScope?.none, .some(.ownLocal), .some(.own(broadcastWipesDeviceState: true)),
        .some(.remoteFull(number: 1)), .some(.remoteCleanup(number: 1))
    ])
    func pinFollowsThePlanOfTheInterruptedRun(scope: AppResetScope?) {
        let policy = AppResetEmergencyPolicy.forInterruptedRun(scope: scope)
        #expect(policy.deletesParentalControl == AppResetPlan.steps(for: scope).contains(.deleteParentalControl))
    }

    @Test func unreadableMarkerIsFactoryState() {
        #expect(AppResetEmergencyPolicy.unreadableMarker == AppResetEmergencyPolicy(
            keepsCloudSyncDisabled: false, deletesParentalControl: true
        ))
    }

    @Test func policyRoundTripsThroughCodable() throws {
        let policy = AppResetEmergencyPolicy(keepsCloudSyncDisabled: true, deletesParentalControl: false)
        let data = try JSONEncoder().encode(policy)
        #expect(try JSONDecoder().decode(AppResetEmergencyPolicy.self, from: data) == policy)
    }

    // MARK: Marker-Codable

    @Test func oldMarkerWithoutFieldReadsNil() throws {
        let json = #"{"isRunning":true,"lastCompletedStep":"deleteFiles","failureCount":2}"#
        let state = try JSONDecoder().decode(AppResetPersistedState.self, from: Data(json.utf8))
        #expect(state.isRunning)
        #expect(state.lastCompletedStep == .deleteFiles)
        #expect(state.emergencyWipe == nil)
    }

    @Test func markerRoundTripKeepsPolicyAndScope() throws {
        let state = AppResetPersistedState(
            isRunning: true, lastCompletedStep: .disableCloudSync, scope: .remoteFull(number: 4),
            emergencyWipe: .forInterruptedRun(scope: .remoteFull(number: 4))
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(AppResetPersistedState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.emergencyWipe?.deletesParentalControl == false)
    }

    @Test func unmarkedMarkerEncodesWithoutTheField() throws {
        let state = AppResetPersistedState(isRunning: true, lastCompletedStep: nil)
        let text = try #require(String(bytes: JSONEncoder().encode(state), encoding: .utf8))
        #expect(!text.contains("emergencyWipe"))
    }
}
