import Foundation
import SwiftUI
import IPTVModels
import IPTVPlayerSession
import IPTVSync

// B-908 P4e-1 (Plan §28.2 S-M2, §28.17 A3): „Merken beim Wiedergabestart“. Alles hier ist ohne Oberfläche prüfbar.
// Der Player meldet den Wiedergabebeginn (`PlayerSessionModel.playbackBeganGeneration`); die Detailseite hält beim
// Tipp einen Anspruch **außerhalb** des austauschbaren Player-Inhalts und prüft im Rückruf synchron.

/// Die Freigabe, unter der ein Start entstand: Stempel (Sperr- und Katalogzähler, Tor-Generation) und Zustand des
/// Jugendschutz-Tors, wie die Seite sie sieht (wie `MovieDetailScreen.ReleaseIdentity`).
struct PlaybackMemoRelease: Equatable {
    let stamp: TitleDeckStamp
    let gate: ParentalContentGate
}

/// **Der Merk-Anspruch eines Starts** (A3): Präsentations-Kennung, Startinhalt, Besuch, Freigabe und der Zeitpunkt des
/// Tipps (`chosenAt`). Er entsteht beim Tipp, gehört der Seite (nicht dem Player-Inhalt) und wird genau einmal
/// verbraucht.
struct PlaybackMemoClaim: Equatable {
    let presentation: UUID
    let startItemID: String
    let visit: Int
    let release: PlaybackMemoRelease
    let chosenAt: Date
}

enum PlaybackMemoRouting {
    enum Decision: Equatable {
        /// Fremde, ersetzte oder verbrauchte Präsentation, oder nicht die Startfolge: nichts geschieht, der Anspruch bleibt.
        case ignore
        /// Der Anspruch ist verbraucht, es wird nichts gemerkt (Besuch, Freigabe, Tor oder Deck stimmen nicht mehr).
        case drop
        /// Der Anspruch ist verbraucht, und die Fassung der Seite wird gemerkt.
        case remember
    }

    /// Was der Rückruf von jetzt weiß.
    struct Facts {
        /// Die Präsentation, die den Rückruf auslöste (aus der Präsentation, nicht aus dem Player-Inhalt).
        let memoID: UUID?
        /// Der Inhalt, dessen Beginn gemeldet wurde.
        let itemID: String
        let visitIsCurrent: Bool
        let release: PlaybackMemoRelease
        /// Das Deck von jetzt enthält die Fassung der Seite und hat mehr als eine Fassung (M4).
        let deckHoldsShown: Bool
        let gateOpen: Bool
    }

    /// **S-M2 (synchron im Rückruf).** Reihenfolge: erst die Identität (Präsentation, Startinhalt — sonst `ignore`),
    /// dann der Verbrauch, dann die Bedingungen des Merkens.
    static func decide(claim: PlaybackMemoClaim?, facts: Facts) -> Decision {
        guard let claim, let memoID = facts.memoID, claim.presentation == memoID, facts.itemID == claim.startItemID
        else { return .ignore }
        guard facts.visitIsCurrent, claim.release == facts.release, facts.gateOpen, facts.deckHoldsShown else { return .drop }
        return .remember
    }
}

/// Hält den Anspruch **außerhalb** von Seite und Player-Inhalt: in der Hülle der Detailseite (A3).
final class PlaybackMemoBox {
    var claim: PlaybackMemoClaim?
}

/// Wann der Player den Beginn nach außen meldet (Vorgabe ohne Beobachter: nie).
enum PlaybackBeganReport {
    static func mayReport(generation: Int, isCovered: Bool, hasObserver: Bool) -> Bool {
        hasObserver && generation > 0 && !isCovered
    }
}

extension View {
    /// Meldet den Wiedergabebeginn einer Sitzung nach außen (nur mit Beobachter, nur unabgedeckt).
    func reportsPlaybackBegan(
        of session: PlayerSessionModel, isCovered: Bool, to observer: ((PlayableItem) -> Void)?
    ) -> some View {
        onChange(of: session.playbackBeganGeneration, initial: true) { _, generation in
            guard PlaybackBeganReport.mayReport(generation: generation, isCovered: isCovered, hasObserver: observer != nil)
            else { return }
            observer?(session.currentItem)
        }
    }
}
