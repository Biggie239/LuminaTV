import Testing
@testable import IPTVPlayerSession

@Test("B-772: Player-Session-Modul ist als eigenständiges Testziel verfügbar")
func playerSessionModuleIsAvailable() {
    let activity = PlayerSceneActivity.active
    if case .active = activity { } else { Issue.record("Aktiver Zustand fehlt") }
}
