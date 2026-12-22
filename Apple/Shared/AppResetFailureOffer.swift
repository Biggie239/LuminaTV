import Foundation
import IPTVSync

/// Sichtbarer Zustand des App-Resets (B-728, Plan 3.3). Deutsche Bezeichner aus dem Plan als
/// Doku, englische Fallnamen wie im übrigen Projekt üblich.
enum AppResetPhase: Equatable {
    case checkingMarker
    case released
    case resuming
    case running
    case failed(AppResetPersistedState)
    case unreadableMarker
    /// Die Installations-Kennung ist gerade nicht lesbar, und auf der Platte liegt ein
    /// laufender oder unlesbarer Zettel. Fail-closed, nur Wiederholen.
    case identityUnavailable
    /// Der Engine-Aufruf ist geworfen, aber es gibt keinen (mehr laufenden) Marker, aus dem sich
    /// eine `.failed(state)`-Karte bauen ließe — z. B. weil schon das allererste Anlegen des
    /// Fortschritt-Zettels scheiterte (`AppResetError.markerWriteFailed`, B-738). Fail-closed:
    /// Ein geworfener Aufruf darf NIE als `.released` enden, auch ohne auswertbaren Marker.
    case failedWithoutMarker(AppResetError)
    case succeeded
    /// **B-743:** Auf einem anderen Gerät wurde zurückgesetzt, und dieses Gerät hat die Nachricht
    /// gesehen. Die Erklärkarte steht; erst nach dem Wegdrücken läuft der ferngesteuerte Lauf.
    ///
    /// Eigene Phase und nicht `.failed`: Es ist kein Fehler, sondern eine Erklärung — und der
    /// Bootstrap-Baum muss dabei genauso inert sein wie bei einem laufenden Reset, sonst liefe
    /// die App weiter auf einem Bestand, der gleich verschwindet.
    case remoteResetPending(AppResetScope)
    /// **B-886:** Der Reset braucht die Datenbank, und sie startet nicht. Der Zettel selbst kann
    /// dabei einwandfrei lesbar sein — vorher stand hier fälschlich „Zettel nicht lesbar".
    case storeUnavailable(AppResetStoreUnavailable)
    /// **B-886:** „Trotzdem alles löschen" läuft — ohne Datenbank, ohne Knöpfe.
    case emergencyWiping

    var isActivelyRunning: Bool {
        switch self {
        case .checkingMarker, .resuming, .running, .emergencyWiping: true
        case .released, .failed, .unreadableMarker, .identityUnavailable, .succeeded,
             .failedWithoutMarker, .remoteResetPending, .storeUnavailable: false
        }
    }

    /// **B-743:** Der Lauf, den die Erklärkarte nach dem Bestätigen startet.
    var pendingRemoteScope: AppResetScope? {
        if case .remoteResetPending(let scope) = self { return scope }
        return nil
    }

    /// Wie ein erfolgreicher Engine-Aufruf endet — **abhängig vom Scope** (B-743).
    ///
    /// Gibt bewusst nicht nur eine Phase zurück: Der ferngesteuerte Lauf endet nicht in einer
    /// Phase, sondern in einem Übergang, der zusätzlich das Onboarding-Flag löscht und den Baum
    /// neu aufbaut. Genau diese Unterscheidung fehlte im ersten Anlauf, weil beide Wege durch
    /// denselben Ausdruck liefen.
    static func afterSuccessfulEngineCall(
        didCompleteReset: Bool, scope: AppResetScope?
    ) -> AppResetSuccessOutcome {
        guard didCompleteReset else { return .phase(.released) }
        return AppResetTerminalDisposition.forScope(scope) == .onboarding
            ? .finishIntoOnboarding
            : .phase(.succeeded)
    }

    /// Wie ein erfolgreiches Aufgeben endet.
    ///
    /// Beim eigenen Lauf die gewohnte Freigabe. Bei einem ferngesteuerten führt es ins
    /// Onboarding (Entscheid 12): Der Bestand ist womöglich halb geräumt — je nachdem, wie weit
    /// der Lauf kam —, und ein Gerät in diesem Zustand normal weiterlaufen zu lassen wäre die
    /// schlechteste der möglichen Antworten.
    static func afterSuccessfulAbandon(scope: AppResetScope?) -> AppResetSuccessOutcome {
        if scope == .ownLocal { return .finishIntoOnboarding }
        return AppResetTerminalDisposition.forScope(scope) == .onboarding
            ? .finishIntoOnboarding
            : .phase(.released)
    }

    /// Kennung gerade nicht lesbar: nur ein *laufender* oder unlesbarer Zettel sperrt.
    static func afterIdentityUnavailable(peek: FileAppResetStateStore.MarkerFilePeek) -> AppResetPhase {
        switch peek {
        case .missing, .notRunning: .released
        case .running, .unreadable: .identityUnavailable
        }
    }

    /// Fail-closed-Ableitung nach einem geworfenen Engine-Aufruf, dessen Marker sich lesen ließ
    /// (B-738). Läuft der Marker noch, ist das die vertraute Fehler-/Aufgeben-Karte von vorher.
    /// Läuft er NICHT (mehr), heißt das trotzdem nicht „fertig" — der Aufruf ist geworfen, also
    /// bleibt die Karte offen, nur ohne auswertbaren Schritt/Fehlversuchszähler.
    static func afterFailedEngineCall(state: AppResetPersistedState, thrown: AppResetError) -> AppResetPhase {
        state.isRunning ? .failed(state) : .failedWithoutMarker(thrown)
    }
}

/// Reine, wertsemantische Ableitung: Was die Fehler-/Aufgeben-Karte des Reset-Vollbilds aus dem
/// Stand der Engine anzeigen soll (B-728, Plan 3.3/3.10 — „Wiederholen/Aufgeben/nur Aufgeben,
/// Fehlversuchstext, markerClearFailed-Sonderfall"). Ohne Seiteneffekt und ohne Abhängigkeit von
/// Controller oder Engine — deshalb ohne Weiteres per Hosted-Test abgedeckt.
struct AppResetFailureOffer: Equatable {
    /// Welcher Schritt zuletzt fehlgeschlagen ist. `nil` bei `markerClearFailed` (kein
    /// Löschschritt — darf NICHT als „Schritt 1" erscheinen) und beim unlesbaren Marker.
    let failedStep: AppResetStep?
    let failureCount: Int
    /// `false` nur beim unlesbaren Marker — Wiederholen wäre dort derselbe Lesefehler.
    let allowsRetry: Bool
    /// `false`, wenn Aufgeben den laufenden Marker nicht beseitigen könnte (Kennung
    /// gerade nicht lesbar) — fail-closed, nur Wiederholen.
    let allowsAbandon: Bool
    /// Sonderfall: Nur das Löschen des schon fertigen Fortschritt-Zettels ist gescheitert —
    /// kein Löschschritt, eigener Satz statt „Schritt X fehlgeschlagen".
    let isMarkerClearFailure: Bool
    /// Der Zettel selbst war nicht lesbar — es gibt keinen auswertbaren Stand.
    let isUnreadableMarker: Bool
    /// Die Installations-Kennung ist gerade nicht lesbar (Gerät nach Neustart noch
    /// gesperrt). Der Zettel darf nicht als „kein Reset" gelten.
    let isIdentityUnavailable: Bool
    /// Der Zahlencode zum Mitschreiben, wenn der Fehler einen trägt — **für JEDEN Fehlschlag,
    /// nicht nur für den Marker-Fall**. Auf einem Apple TV beim Nutzer
    /// ist diese Karte der einzige Diagnosekanal: Das Protokoll ist `.private`, und ein Foto vom
    /// Fernseher überlebt jede Support-Runde. Ein Schrittfehler ohne Code wäre genau die Lücke,
    /// die uns bei der nächsten Geräteabnahme trifft. `nil`, wenn der Fehler keinen Code trägt —
    /// etwa bei einem Marker aus einer älteren Version.
    let errorToken: ErrorToken?
    /// Trägt allein den Titel „Zettel konnte nicht angelegt werden". Bewusst getrennt vom Token:
    /// Hinge der Titel weiter am Vorhandensein eines Codes, bekäme jeder Schrittfehler mit Code
    /// die falsche Überschrift.
    let isMarkerWriteFailure: Bool
    /// **B-743:** Der gescheiterte Lauf war ferngesteuert — ausgelöst durch ein Zurücksetzen auf
    /// einem anderen Gerät. Die Karte stellt dann einen erklärenden Vorsatz voran, weil der Nutzer
    /// diesen Vorgang auf DIESEM Gerät nie ausgelöst hat und sonst nicht wüsste, wovon die
    /// Fehlermeldung spricht.
    ///
    /// **„Aufgeben" bedeutet hier etwas anderes** als beim eigenen Reset: nicht „unvollständig
    /// gelöscht und Sperre auf", sondern „kommt nicht wieder" — die Nummer gilt als erledigt, was
    /// noch da ist bleibt, und die App startet bei der Einrichtung.
    let isRemoteRun: Bool

    /// Domain/Code, wie sie die Karte anzeigen darf — bereits an der Quelle sanitisiert
    /// (`AppResetError.sanitizedIdentity(of:)`), hier nur noch zum Anzeigen durchgereicht.
    struct ErrorToken: Equatable {
        let domain: String?
        let code: Int

        /// Ein Token ohne jede Aussage gibt es nicht: Weder Domain noch Code hieße auf dem
        /// Schirm „fremder Bereich 0" — eine erfundene Ursache mit erfundener Zahl.
        init?(domain: String?, code: Int) {
            guard domain != nil || code != 0 else { return nil }
            self.domain = domain
            self.code = code
        }
    }

    init(state: AppResetPersistedState) {
        isRemoteRun = state.scope?.remoteNumber != nil
        failedStep = state.failedStep
        failureCount = state.failureCount
        allowsRetry = true
        // B-886: Ein gescheitertes Notlöschen kennt nur „Wiederholen" — Aufgeben bräuchte die
        // Engine und damit die Datenbank, und die Engine weist einen markierten Zettel ab.
        allowsAbandon = state.emergencyWipe == nil
        isMarkerClearFailure = state.lastFailure == .markerClearFailed
        isUnreadableMarker = false
        isIdentityUnavailable = false
        isMarkerWriteFailure = false
        // Der persistierte Fehler ist die einzige Quelle für den Code — genau deshalb trägt
        // `stepFailed` ihn überhaupt mit. Alt-Marker ohne die Felder liefern `nil`.
        if case .stepFailed(_, let domain, let code) = state.lastFailure {
            errorToken = ErrorToken(domain: domain, code: code)
        } else {
            errorToken = nil
        }
    }

    private init(
        failedStep: AppResetStep?, failureCount: Int, allowsRetry: Bool,
        allowsAbandon: Bool, isMarkerClearFailure: Bool,
        isUnreadableMarker: Bool, isIdentityUnavailable: Bool,
        errorToken: ErrorToken? = nil, isMarkerWriteFailure: Bool = false,
        isRemoteRun: Bool = false
    ) {
        self.isRemoteRun = isRemoteRun
        self.failedStep = failedStep
        self.failureCount = failureCount
        self.allowsRetry = allowsRetry
        self.allowsAbandon = allowsAbandon
        self.isMarkerClearFailure = isMarkerClearFailure
        self.isUnreadableMarker = isUnreadableMarker
        self.isIdentityUnavailable = isIdentityUnavailable
        self.errorToken = errorToken
        self.isMarkerWriteFailure = isMarkerWriteFailure
    }

    /// Der Zettel war nicht lesbar (oder `Application Support` selbst nicht erreichbar) — nur
    /// Aufgeben, kein Wiederholen.
    static let unreadableMarker = AppResetFailureOffer(
        failedStep: nil, failureCount: 0, allowsRetry: false, allowsAbandon: true,
        isMarkerClearFailure: false, isUnreadableMarker: true,
        isIdentityUnavailable: false
    )

    /// Die Kennung ist vorübergehend nicht lesbar — Wiederholen, kein Aufgeben.
    /// Aufgeben könnte den Zettel nicht als aufgegeben festschreiben.
    static let identityUnavailable = AppResetFailureOffer(
        failedStep: nil, failureCount: 0, allowsRetry: true, allowsAbandon: false,
        isMarkerClearFailure: false, isUnreadableMarker: false,
        isIdentityUnavailable: true
    )

    /// Kein Marker auswertbar, der Aufruf ist aber geworfen (B-738) — Wiederholen (derselbe
    /// Fokus-Start wie bei einer normalen Schrittfehler-Karte) und Aufgeben. KEIN
    /// Fehlversuchszähler: Ohne laufenden Marker ist er nicht persistierbar, eine In-Memory-
    /// Attrappe wäre nach einem App-Neustart falsch.
    static func failedWithoutMarker(_ error: AppResetError) -> AppResetFailureOffer {
        // **Nur der echte Marker-Schreibfehler bekommt die Marker-Geschichte.** Ein Fallback mit
        // `(nil, 0)` wäre nicht harmlos: Die Zahlenzeile hängt am Vorhandensein eines Tokens,
        // also stünde bei JEDEM anderen Fehler ohne Marker „Der Fortschritt-Zettel konnte nicht
        // angelegt werden" samt „fremder Bereich 0" auf dem Schirm — eine erfundene Ursache und
        // ein erfundener Code.
        let token: ErrorToken? = if case .markerWriteFailed(let domain, let code) = error {
            ErrorToken(domain: domain, code: code)
        } else {
            nil
        }
        return AppResetFailureOffer(
            failedStep: nil, failureCount: 0, allowsRetry: true, allowsAbandon: true,
            isMarkerClearFailure: false, isUnreadableMarker: false,
            isIdentityUnavailable: false, errorToken: token,
            isMarkerWriteFailure: { if case .markerWriteFailed = error { true } else { false } }()
        )
    }
}

/// Wohin ein beendeter Reset-Lauf führt (B-743).
///
/// **Warum das ein eigener Typ ist und keine `if`-Kette an drei Stellen.** Der Produktvertrag
/// „eigener Lauf zeigt eine Erfolgskarte, ferngesteuerter geht direkt ins Onboarding" stand
/// vorher implizit in den gemeinsamen Abschlusswegen — und wurde dort schlicht vergessen. Als
/// benannter Wert ist er einmal geschrieben, an einer Stelle prüfbar und kann nicht mehr an
/// einem von drei Ausgängen fehlen.
enum AppResetTerminalDisposition: Equatable {
    /// Der Nutzer hat den Reset auf diesem Gerät selbst ausgelöst und darf sehen, dass er durch
    /// ist.
    case successCard
    /// Ferngesteuert: kein Erfolgsbild, kein zweiter Tipp — direkt in die Einrichtung
    /// (Entscheid 3 und 12).
    case onboarding

    static func forScope(_ scope: AppResetScope?) -> Self {
        scope?.remoteNumber != nil ? .onboarding : .successCard
    }
}

/// Das Ergebnis eines beendeten Laufs: entweder eine Phase oder der Übergang ins Onboarding.
///
/// **Warum kein reiner Phasenwert.** Der ferngesteuerte Abschluss ist mehr als eine Anzeige — er
/// löscht das Onboarding-Flag und baut den Baum neu auf. Als Phase getarnt wäre er an drei
/// Ausgängen einzeln nachzubauen gewesen; als eigener Fall kann ihn kein Ausgang vergessen.
enum AppResetSuccessOutcome: Equatable {
    case phase(AppResetPhase)
    case finishIntoOnboarding
}
