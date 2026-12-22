import Foundation
import SwiftData
import SwiftUI
import UIKit
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR A: Die Trichter verlangen eine Berechtigung (Pflichtparameter) und weigern sich bei
/// jeder falschen — am Schreibort, nicht an der Ansicht. Dazu das Routing hinter dem Tor.
@Suite @MainActor struct ParentalSensitiveFunnelsHostedTests {
    private struct NoPasscode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { false }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private struct WithPasscode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    /// Ein Build ohne Jugendschutz hat jedes Tor offen und stellt jede Berechtigung aus.
    private func openModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: NoPasscode(), isOffered: false)
    }

    /// Ein Modell mit PIN und gesperrter Sitzung: jedes Tor ist zu, keine Berechtigung entsteht.
    private func lockedModel() async -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        let model = ParentalControlModel(store: store, authenticator: WithPasscode(), isOffered: true)
        await model.load()
        if let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        #expect(model.hasPIN)
        model.appEnteredBackground()
        return model
    }

    private func target() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Ziel", credentialRef: UUID(), createdAt: Date())
    }

    @Test func aLockedSessionHandsOutNoTokenForSources() async {
        let model = await lockedModel()
        #expect(model.authorization(for: .sourceManagement) == nil)
        #expect(model.authorization(for: .appReset) == nil)
    }

    // MARK: - Quelle wechseln (Q12)

    @Test func switchRefusesATokenForAnotherArea() throws {
        let coordinator = SourceSwitchCoordinator.shared
        coordinator.cancelPreparationWork()
        _ = coordinator.finishSwitch(targetID: UUID())
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = openModel()
        for token in [
            try #require(model.authorization(for: .appReset)),
            try #require(model.authorization(for: .contentLocks)),
            .forgottenPINLocalReset,
        ] {
            coordinator.request(authorization: token, target: target(), committedSourceID: UUID(), container: container)
            #expect(!coordinator.isPresented, "Ein fremder Bereich darf keinen Wechsel starten.")
        }
        coordinator.request(
            authorization: try #require(model.authorization(for: .sourceManagement)),
            target: target(), committedSourceID: UUID(), container: container
        )
        #expect(coordinator.isPresented)
        coordinator.cancelPreparationWork()
        _ = coordinator.finishSwitch(targetID: UUID())
    }

    // MARK: - Zurücksetzen (R1, R3)

    @Test func resetRefusesAForeignAreaTokenBeforeChangingAnything() async throws {
        let controller = AppResetController()
        let before = controller.phase
        let model = openModel()
        let started = await controller.startFromSettings(
            authorization: try #require(model.authorization(for: .sourceManagement)),
            pipHolder: PiPPlaybackHolder(), importFlowController: ImportFlowController(),
            deleteCloudData: false, broadcastWipesDeviceState: false
        )
        #expect(!started)
        #expect(controller.phase == before)
        #expect(controller.activeScope == nil)
    }

    @Test func forgottenPINTokenRefusesCloudDeletionAndRemoteWipe() async {
        for (cloud, remote) in [(true, false), (false, true), (true, true)] {
            let controller = AppResetController()
            let before = controller.phase
            let started = await controller.startFromSettings(
                authorization: .forgottenPINLocalReset,
                pipHolder: PiPPlaybackHolder(), importFlowController: ImportFlowController(),
                deleteCloudData: cloud, broadcastWipesDeviceState: remote
            )
            #expect(!started, "cloud=\(cloud) remote=\(remote)")
            #expect(controller.phase == before)
            #expect(controller.activeScope == nil)
        }
    }

    // MARK: - Routing hinter dem Tor (Q3, Q7)

    @Test func theSourcesPageIsTheOnlyGatedSettingsPage() {
        // B-905 PR 6 (N-4): „TV-Programm“ teilt das Tor „Quellen“; sonst trägt keine Seite eines.
        for page in SettingsPage.allCases {
            #expect((page.gatedArea != nil) == [.sources, .tvProgramme].contains(page), "\(page)")
        }
    }
}
