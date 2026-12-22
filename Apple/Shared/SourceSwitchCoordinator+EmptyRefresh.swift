import Foundation
import IPTVSync

/// B-720. Seit B-773/B-774 steckt die Leerheitsprüfung selbst (vormals `emptyRefreshOfferIfNeeded`
/// hier, mit eigenem Kanalzahl-Lesen und eigener Fehlerbehandlung) in `AutoRefreshPolicy.plan`
/// (`IPTVSync`) — gelesen wird jetzt zentral über `SourceSwitchCoordinator.automaticRefreshPlan`
/// (`SourceSwitchCoordinator+AutoRefresh.swift`), das auch den Start-/Vordergrund-Auslöser bedient.
/// Übrig bleiben hier nur noch die beiden Halter des Dialog-Zustands — seit dem Umbau der Automatik
/// für beide Anlässe der Rückfrage, die leere und die zu alte Quelle.
extension SourceSwitchCoordinator {
    func dismissRefreshOffer() {
        pendingRefreshOffer = nil
    }

    func presentRefreshOffer(_ source: SourceSnapshot) {
        pendingRefreshOffer = source
    }
}
