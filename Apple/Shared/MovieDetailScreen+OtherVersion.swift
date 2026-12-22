import SwiftUI
import IPTVModels
import IPTVSync

/// **„Andere Fassung wählen“ aus der Fehleransicht der Filmseite** (B-908 P4e-2, Plan §28.3). Der Druck reserviert
/// synchron ein Ticket **aus den gebundenen Werten des Angebots** und schließt den Player; der Abschluss genau dieser
/// Präsentation (`onDisappear` des Covers, dann `onDismiss`) verbraucht es (S-E1) und wechselt direkt (genau eine weitere
/// Fassung) oder öffnet den Dialog. Der Wechsel geht durch `chooseVersion` (S2, unverändert). Der Film startet auf der neuen Seite einmal von selbst (S-A, E3/E9).
/// Fehleraktion, Schließrücklauf und Dialogaktion wirken nur unter der Identität ihrer Entstehung.
extension MovieDetailScreen {
    /// Die Kennung der Player-Präsentation, die jetzt offen ist (in der Prüfnaht die des angenommenen Starts).
    var openPresentationID: UUID? {
        playerPresentation?.closeID ?? versionSwitch?.probe?.otherVersion.recordedPresentation
    }

    /// Das Angebot für den Player — nur mit einer Darstellung von jetzt (A5). Es **bindet** Präsentation, Darstellung und
    /// Tor-Zustand beim Erzeugen (W1); eine alte Aktion stellt nie ein Ticket unter einem neuen Stand aus.
    func versionOffer(for presentation: UUID?) -> PlayerVersionOffer? {
        guard let presentation, versionGateOpen, let current = versionPresentation else { return nil }
        let bound = OtherVersionBinding(presentation: presentation, token: current.token, gate: parentalControl.contentGate)
        return PlayerVersionOffer { failed in chooseOtherVersion(bound, failed: failed) }
    }

    /// **Der Druck (Auslöser, synchron):** gegen die gebundene Identität prüfen, Ticket aus den gebundenen Werten, Player schließen.
    func chooseOtherVersion(_ bound: OtherVersionBinding, failed: PlayerVersionOffer.Failed) {
        guard OtherVersionRouting.mayPress(
            bound, openPresentation: openPresentationID, presentation: versionPresentation,
            gate: parentalControl.contentGate, gateOpen: versionGateOpen
        ) else { return }
        otherVersion.ticket = OtherVersionTicket(bound, failed: failed.episode)
        playerPresentation = nil
        versionSwitch?.probe?.otherVersion.recordedPresentation = nil
        versionSwitch?.probe?.otherVersion.closedByPress = bound.presentation
    }

    /// `onDismiss` der Seite: für den Prüfstand nur vermerkt (Reihenfolge der Rückrufe); es löst nichts auf.
    func notePlayerDismissed() {
        versionSwitch?.probe?.otherVersion.noteCallback("dismiss")
    }

    /// **Das Verschwinden eines Covers (`onDisappear`) mit der Kennung seiner eigenen Präsentation löst S-E1 auf** (W3):
    /// Das Ticket muss genau dieser Kennung gehören, und es darf keine Präsentation offen sein. Das ungebundene
    /// `onDismiss` löst nie auf; der Zustand der Seite hält keinen Schließzustand.
    func playerDisappeared(_ presentation: UUID) {
        versionSwitch?.probe?.otherVersion.noteCallback("disappear")
        guard let ticket = otherVersion.takeTicket(closedBy: presentation, openPresentation: openPresentationID) else { return }
        let outcome = OtherVersionRouting.decide(
            ticket: ticket, presentation: versionPresentation, gate: parentalControl.contentGate,
            gateOpen: TitleGroupingReadGate.snapshot.isOpen, visitIsCurrent: isCurrentVisit
        )
        switch outcome {
        case .none: return
        case .direct(let streamID): switchToOther(streamID, ticket: ticket)
        case .dialog: otherVersion.dialog = OtherVersionDialog(ticket: ticket)
        }
    }

    /// Wechselt durch S2 mit dem Token des Tickets und gibt der Hülle den Autostart-Auftrag im selben synchronen Zug mit.
    func switchToOther(_ streamID: String, ticket: OtherVersionTicket) {
        guard let versionSwitch else { return }
        versionSwitch.handoff.next = DetailAutostart(stamp: ticket.token.stamp, gate: ticket.gate)
        chooseVersion(DetailVersionChoice(streamID: streamID, token: ticket.token))
        versionSwitch.handoff.next = nil
    }

    /// **Wahl im Dialog (W4):** nur für den jetzigen Dialog; danach folgt S2 mit dem Token des Tickets.
    func chooseFromDialog(_ streamID: String, dialog: OtherVersionDialog) {
        guard otherVersion.dialog?.id == dialog.id else { return }
        otherVersion.dialog = nil
        switchToOther(streamID, ticket: dialog.ticket)
    }

    /// Schließen oder Entwertung wirkt nur auf den Dialog mit dieser Kennung (W4). `via` nennt den Weg (nur Prüfnaht, B-951).
    func closeDialog(_ id: UUID, via: OtherVersionCloseVia) {
        let hit = otherVersion.dialog?.id == id
        versionSwitch?.probe?.otherVersion.noteClose(id, via: via, hit: hit)
        if hit { otherVersion.dialog = nil }
    }

    /// Der Dialog — gezeichnet wird nur, was Ticket und Darstellung von jetzt hergeben (A5).
    var otherVersionDialog: OtherVersionDialogModifier {
        let shown = OtherVersionRouting.shown(
            otherVersion.dialog, presentation: versionPresentation, gate: parentalControl.contentGate, gateOpen: versionGateOpen
        )
        versionSwitch?.probe?.otherVersion.observe(
            shown: shown,
            choose: { id in if let shown { chooseFromDialog(id, dialog: shown.dialog) } },
            cancel: { if let shown { closeDialog(shown.dialog.id, via: .probe) } }
        )
        versionSwitch?.probe?.otherVersion.observe(
            offer: { versionOffer(for: openPresentationID) },
            disappeared: { playerDisappeared($0) },
            dismissed: { playerDismissed() }
        )
        return OtherVersionDialogModifier(shown: shown, close: closeDialog, onChoose: chooseFromDialog)
    }

    // MARK: Autostart (S-A)

    /// Wird `true`, sobald die neue Seite einen offenen Auftrag hat, ihr Knopf bereit ist und kein Player offen ist.
    var autostartTrigger: Bool {
        versionSwitch?.autostart != nil && playButtonEnabled && playerPresentation == nil
    }

    /// Verbraucht den Auftrag ohne Start (manueller Start, Hintergrund, Ersatz).
    func dropAutostart() { _ = versionSwitch?.takeAutostart() }

    /// **S-A:** Der Auftrag wird verbraucht und startet nur, wenn Besuch, Zähler, Tor-Zustand und Standlauf noch die der
    /// Erfassung sind, die App im Vordergrund ist und der Knopf bereit ist. Kein `await` zwischen Prüfung und Start.
    func startAutostart() {
        guard let versionSwitch, let wish = versionSwitch.takeAutostart() else { return }
        guard scenePhase == .active, isCurrentVisit, versionGateOpen, playerPresentation == nil, playButtonEnabled,
              wish.holds(stamp: deckStamp, gate: parentalControl.contentGate, standRun: titleStand.run)
        else { return }
        showPlayer(resumePolicy: .automatic, offer: nil)
    }
}
