import Foundation
import IPTVModels
import IPTVPlayerSession

// B-908 P4e-2: Die Fehleraktion „Andere Fassung wählen“ des Players wirkt nur unter der Fehleridentität, unter
// der sie gezeichnet wurde: Retry-Generation, Inhaltskennung und Fehlerphase. Alles Rechnerische ist rein und ohne Sitzung prüfbar.

/// **Die Fehleridentität der Fehleransicht.** Der Player hält genau eine Instanz je Start (außerhalb des austauschbaren
/// Inhalts, im Wrapper `PlayerScreen`). Die Generation steigt **synchron** beim Tipp auf „Erneut versuchen“, also vor dem
/// asynchronen Neuaufbau der Sitzung; `covered` spiegelt das Tor (Abdecken) live, nicht als gemerkte Kopie.
@MainActor
final class PlayerErrorActionGate {
    private(set) var generation = 0
    private(set) var covered = false

    /// Was beim Zeichnen gebunden wird: Generation, Inhaltskennung und die Folgennummern **dieses** Inhalts.
    struct Bound: Equatable {
        let generation: Int
        let itemID: String
        let episode: EpisodeNumbering?
    }

    func retried() { generation += 1 }
    func setCovered(_ value: Bool) { covered = value }

    func bind(itemID: String, episode: EpisodeNumbering?) -> Bound {
        Bound(generation: generation, itemID: itemID, episode: episode)
    }

    /// **Am Druck:** Nur wenn nicht abgedeckt, die Sitzung noch im Fehler steht, kein Retry dazwischen lag und der Inhalt
    /// derselbe ist, gehen die gebundenen Nummern weiter — nie die der Sitzung von jetzt.
    func resolve(_ bound: Bound, isFailed: Bool, currentItemID: String) -> PlayerVersionOffer.Failed? {
        guard !covered, isFailed, bound.generation == generation, bound.itemID == currentItemID else { return nil }
        return PlayerVersionOffer.Failed(episode: bound.episode)
    }
}

/// Das Angebot der Seite zusammen mit der Fehleridentität des Players; so bleibt `PlayerScreenContent` bei einer Eigenschaft.
struct PlayerBoundOffer {
    let offer: PlayerVersionOffer
    let gate: PlayerErrorActionGate
}

/// Wer ein Angebot bekommt: Die Rückkehr aus Bild-in-Bild nie — die Seite, die es gäbe, ist nicht mehr die des Starts.
enum PlayerOfferRule {
    static func carried(_ offer: PlayerVersionOffer?, isRestoringFromPiP: Bool) -> PlayerVersionOffer? {
        isRestoringFromPiP ? nil : offer
    }
}

extension PlayerScreenContent {
    /// „Erneut versuchen“: Die Fehleraktion wird **sofort** ungültig, bevor die Sitzung asynchron neu aufbaut.
    func retryTapped() {
        versionOffer?.gate.retried()
        session.retryPlayback()
    }

    /// Die Aktion für den dritten Knopf (nur unabgedeckt und mit Angebot), gebunden an die Fehleridentität des Zeichnens.
    func chooseOtherVersionAction() -> (() -> Void)? {
        guard let bound = versionOffer, !isCovered else { return nil }
        let item = session.currentItem
        let token = bound.gate.bind(itemID: item.id, episode: item.episodeNumbering)
        return { [session] in
            var isFailed = false
            if case .failed = session.phase { isFailed = true }
            guard let failed = bound.gate.resolve(token, isFailed: isFailed, currentItemID: session.currentItem.id) else { return }
            bound.offer.choose(failed)
        }
    }
}
