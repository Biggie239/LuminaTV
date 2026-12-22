import Testing
@testable import IPTVPairing

/// Kurzform NUR für die Testsignaturen unten (line_length) — keine eigene Bedeutung.
private typealias PendingResolution = CheckedContinuation<ConfirmationResolution, Never>

/// B-520: `ConfirmationCancellation` ist die reine, von SwiftUI/`@State`
/// unabhängige Holder-Logik hinter `CredentialPairingScanView.confirmTransfer` — extrahiert, damit
/// genau dieser Race ("View verlassen, NACHDEM der Kanal `.ack` gesendet
/// hat, aber BEVOR `confirmTransfer` seine Continuation registriert"), ohne View-`@State`-Umgebung
/// oder echte Netzwerk-Fixtures reproduzierbar ist.

@Test func cancelBeforeRegistrationResolvesCancelledInsteadOfHanging() async {
    // Simuliert genau diesen Fall: `withTaskCancellationHandler` ruft `onCancel` für einen bereits
    // abgebrochenen Task SOFORT auf, noch bevor `operation` überhaupt läuft — hier vorgezogen
    // nachgestellt, indem `cancel()` VOR `register(_:)` aufgerufen wird.
    //
    // B-520/B-531: löst NICHT mehr mit `.declined` auf (das wäre von einer echten
    // Nutzer-Ablehnung nicht unterscheidbar) — `SenderCoordinator.run` braucht `.cancelled`, um
    // hier kein zum Scheitern verurteiltes `.declined`-Frame aus einer toten Task zu senden.
    let holder = ConfirmationCancellation()
    holder.cancel()

    let resolution = await withCheckedContinuation { (continuation: PendingResolution) in
        holder.register(continuation)
    }

    #expect(resolution == .cancelled)
}

@Test func registerThenResumeConfirmedDeliversConfirmed() async {
    // Happy Path darf durch den Fix nicht brechen: eine ECHTE Nutzer-Bestätigung (Button-Tap)
    // muss weiterhin unverändert durchkommen.
    let holder = ConfirmationCancellation()

    let resolution = await withCheckedContinuation { (continuation: PendingResolution) in
        holder.register(continuation)
        #expect(holder.resume(true) == true)
    }

    #expect(resolution == .confirmed)
}

@Test func registerThenResumeDeclinedDeliversDeclinedNotCancelled() async {
    // B-531: eine explizite Ablehnung (Dialog-Button, sichtbarer „Abbrechen"-Button im
    // Bestätigungsschritt) muss `.declined` liefern — NICHT `.cancelled`, sonst würde
    // `confirmTransfer` daraus fälschlich eine Cancellation machen und die Ablehnung dem
    // Empfänger gar nicht mehr melden.
    let holder = ConfirmationCancellation()

    let resolution = await withCheckedContinuation { (continuation: PendingResolution) in
        holder.register(continuation)
        #expect(holder.resume(false) == true)
    }

    #expect(resolution == .declined)
}

@Test func secondResumeAfterResolutionIsANoOpAndDoesNotCrash() async {
    // Ein Button-Tap löst zusätzlich den `isPresented`-Dismiss der Dialog-Binding aus — der
    // zweite `resolveConfirmation`-Aufruf in der View darf die (bereits aufgelöste) Continuation
    // NICHT ein zweites Mal bedienen (würde crashen).
    let holder = ConfirmationCancellation()

    _ = await withCheckedContinuation { (continuation: PendingResolution) in
        holder.register(continuation)
        #expect(holder.resume(false) == true)
    }

    #expect(holder.resume(true) == false)
}

@Test func cancelAfterResolutionIsANoOp() async {
    // Cancellation NACH einer bereits abgeschlossenen Bestätigung (View verschwindet erst, NACHDEM
    // der Tap verarbeitet wurde) darf die Continuation nicht ein zweites Mal bedienen.
    let holder = ConfirmationCancellation()

    _ = await withCheckedContinuation { (continuation: PendingResolution) in
        holder.register(continuation)
        #expect(holder.resume(true) == true)
    }

    holder.cancel() // darf NICHT versuchen, die bereits verbrauchte Continuation erneut zu bedienen
}
