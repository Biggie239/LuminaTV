import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Eindeutige Ticketnummer eines Film-Fortsetzangebots** (B-908 P5e, Plan §29.2, A10).
/// Zählt über die gesamte Lebensdauer der Sitzung streng monoton hoch und wird nie wiederverwendet:
/// Ablauf-Task, Schließen, Annahme und Systemaktion wirken immer nur auf ihr eigenes Angebot.
public struct TitleResumeOfferTicket: Hashable, Equatable, Sendable {
    public let serial: Int

    public init(serial: Int) {
        self.serial = serial
    }
}

/// **Das veröffentlichte Film-Fortsetzangebot** („Bei 40:00 fortsetzen“, B-908 P5e, D5, K13).
/// Trägt bewusst nur Ticket und Zielsekunden — nie einen Fassungsnamen oder Titel (J12).
public struct TitleResumeOffer: Equatable, Sendable {
    public let ticket: TitleResumeOfferTicket
    public let seconds: Double

    public init(ticket: TitleResumeOfferTicket, seconds: Double) {
        self.ticket = ticket
        self.seconds = seconds
    }

    /// Gerundete Sekunden für die Zeitanzeige („Bei 40:00 fortsetzen“).
    public var displaySeconds: Int { max(0, Int(seconds.rounded())) }
}

/// Was `applyTitleStart` im selben synchronen Zug veröffentlicht (S-PO).
struct PendingTitleOffer {
    let seconds: Double
    let mark: TitleStartMark
    let entry: TitleEntryRef
    let stamp: TitleDeckStamp
    let access: TitleResumeAccess
}

/// Laufzeitzustand des Film-Fortsetzangebots in `PlayerSessionModel` (nicht beobachtet; die UI liest
/// `presentedTitleResumeOffer` / `activeTitleResumeOffer`).
@MainActor
final class TitleResumeOfferRuntime {
    struct Active {
        let offer: TitleResumeOffer
        let mark: TitleStartMark
        let entry: TitleEntryRef
        let stamp: TitleDeckStamp
        let access: TitleResumeAccess
    }

    var serial = 0
    var active: Active?
    var expiryTask: Task<Void, Never>?
    var isInPiP = false
}

/// **Lebenszyklus des Film-Fortsetzangebots** (B-908 P5e, Plan §29.2, §29.3 S-PO / S-O, D5, A10, KO1–KO8).
///
/// - **Veröffentlichung (S-PO):** synchron im selben Zug wie `applyTitleStart`, ohne `await`.
/// - **Annahme (S-O):** synchron gegen Ticket, Abdeckung, Besitz (`isTitleStartOwned`) und Live-Stempel.
/// - **Verfall:** nach 15 Sekunden (über `Dependencies.sleep`), bei eigenem Spulen, Verdrängung, Engine-Tausch,
///   neuem Versuch, Bild-in-Bild, Abdeckung sowie Sperr-, Katalog- oder Torwechsel.
/// - **A10:** Ablauf-Task und Schließen berühren ausschließlich ihr eigenes Ticket.
extension PlayerSessionModel {
    /// Anzeigedauer des Film-Angebots nach Nutzerentscheid D5 (15 Sekunden).
    public static let titleResumeOfferDuration: Duration = .seconds(15)

    /// Das aktuell gültige Film-Angebot, **live gegen Besitz, Abdeckung, PiP, ungeklärten AVKit-Zeitsprung und
    /// Stempel geprüft** (J12, KO-H3): Ändert sich Sperre, Katalog, Lese-Tor, PiP oder wartet
    /// ein Zeitsprung auf seine Zuordnung, liefert diese Eigenschaft sofort `nil`, noch bevor ein `.onChange` nachzieht.
    public var activeTitleResumeOffer: TitleResumeOffer? {
        guard !isOfferBlockedByUnverifiedEngineJump else { return nil }
        return validActiveOffer()?.offer
    }

    /// `true`, solange die aktive AVKit-Engine einen Zeitsprung vor dem zugehörigen Abschluss in Prüfung hält.
    private var isOfferBlockedByUnverifiedEngineJump: Bool {
        (engine as? AVKitPlaybackEngine)?.hasUnverifiedTimeJump == true
    }

    /// **Die eine synchrone Gültigkeitsprüfung** für Lesen, Annahme und Neuvalidierung.
    private func validActiveOffer(for ticket: TitleResumeOfferTicket? = nil) -> TitleResumeOfferRuntime.Active? {
        guard let shown = presentedTitleResumeOffer,
              let active = titleResumeOfferRuntime.active,
              active.offer.ticket == shown.ticket,
              ticket == nil || active.offer.ticket == ticket,
              !intentState.isCovered,
              !titleResumeOfferRuntime.isInPiP,
              isTitleStartOwned(active.mark),
              active.access.ticket(active.entry)?.stamp == active.stamp
        else { return nil }
        return active
    }

    /// **S-PO:** Veröffentlicht das Angebot synchron im selben Zug wie `applyTitleStart` und startet die
    /// 15-Sekunden-Ablaufaufgabe für genau dieses Ticket. Während Bild-in-Bild oder Abdeckung wird kein Angebot
    /// angelegt; der eigene Startsprung bleibt davon unberührt.
    func publishTitleResumeOffer(_ pending: PendingTitleOffer) {
        guard !titleResumeOfferRuntime.isInPiP, !intentState.isCovered else {
            revokeTitleResumeOffer()
            return
        }
        titleResumeOfferRuntime.expiryTask?.cancel()
        titleResumeOfferRuntime.expiryTask = nil
        titleResumeOfferRuntime.serial += 1
        let ticket = TitleResumeOfferTicket(serial: titleResumeOfferRuntime.serial)
        let offer = TitleResumeOffer(ticket: ticket, seconds: pending.seconds)
        titleResumeOfferRuntime.active = TitleResumeOfferRuntime.Active(
            offer: offer, mark: pending.mark, entry: pending.entry, stamp: pending.stamp, access: pending.access
        )
        presentedTitleResumeOffer = offer
        let sleep = dependencies?.sleep ?? { try await Task.sleep(for: $0) }
        titleResumeOfferRuntime.expiryTask = Task { [weak self] in
            do {
                try await sleep(Self.titleResumeOfferDuration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.expireTitleResumeOffer(ticket: ticket)
        }
    }

    /// **S-O:** Nimmt das Angebot synchron an. Prüft Ticket, Abdeckung, PiP, Besitz, Live-Stempel sowie einen
    /// noch ungeklärten AVKit-Zeitsprung, verbraucht das Angebot einmalig und springt im selben Zug auf die
    /// Zielsekunden (kein `await`).
    @discardableResult
    public func acceptTitleResumeOffer(_ ticket: TitleResumeOfferTicket) -> Bool {
        guard let active = validActiveOffer(for: ticket), let engine else {
            revokeTitleResumeOffer(ticket: ticket)
            return false
        }
        guard !isOfferBlockedByUnverifiedEngineJump else { return false }
        revokeTitleResumeOffer(ticket: ticket)
        engine.seek(to: active.offer.seconds)
        return true
    }

    /// Schließt genau dieses Angebot (A10: ein altes Ticket berührt kein neueres Angebot).
    public func dismissTitleResumeOffer(_ ticket: TitleResumeOfferTicket) {
        revokeTitleResumeOffer(ticket: ticket)
    }

    /// Eigenes Spulen des Nutzers entwertet ein sichtbares Angebot sofort.
    public func noteUserSeek() {
        revokeTitleResumeOffer()
    }

    /// Eintritt in Bild-in-Bild entwertet ein sichtbares Angebot synchron, noch bevor SwiftUI neu zeichnet.
    public func notePiPActive(_ active: Bool) {
        titleResumeOfferRuntime.isInPiP = active
        if active { revokeTitleResumeOffer() }
    }

    /// Prüft den Stempel des laufenden Angebots erneut (Sperr-, Katalog- oder Lese-Tor-Wechsel) und räumt es
    /// sofort ab, wenn er nicht mehr gilt.
    public func revalidateTitleResumeOffer() {
        guard let active = titleResumeOfferRuntime.active else { return }
        if validActiveOffer(for: active.offer.ticket) == nil {
            revokeTitleResumeOffer(ticket: active.offer.ticket)
        }
    }

    /// Ablauf der 15-Sekunden-Frist für genau dieses Ticket (A10).
    func expireTitleResumeOffer(ticket: TitleResumeOfferTicket) {
        revokeTitleResumeOffer(ticket: ticket)
    }

    /// Räumt das Angebot ab — mit `ticket` nur genau dieses (A10), mit `nil` bedingungslos (Verdrängung,
    /// Versuchsende, Abbau, Spulen).
    func revokeTitleResumeOffer(ticket: TitleResumeOfferTicket? = nil) {
        if let ticket, titleResumeOfferRuntime.active?.offer.ticket != ticket { return }
        titleResumeOfferRuntime.expiryTask?.cancel()
        titleResumeOfferRuntime.expiryTask = nil
        titleResumeOfferRuntime.active = nil
        if presentedTitleResumeOffer != nil {
            presentedTitleResumeOffer = nil
        }
    }
}
