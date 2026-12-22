import CryptoKit
import Foundation
import os

/// Das Geheimnis, das der Ausliefer-Dienst nach bestandenem Nachweis herausgibt: der TMDB-Schlüssel
/// (`/v1`, B-902). Der Abhol-Ablauf kennt nur Wert und Frische.
///
/// **Bewusst ohne `Equatable` und mit verdecktem Wert:** Ein Vergleich in einem Testfehler oder
/// eine Interpolation in einer Protokollzeile würde sonst den Wert ausschreiben.
struct VendedSecret: Sendable {
    let value: String
    let expiresIn: TimeInterval
}

extension VendedSecret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "VendedSecret(<verdeckt>, expiresIn: \(expiresIn))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["expiresIn": expiresIn], displayStyle: .struct) }
}

/// Der Weg ins Protokoll — als Naht, damit ein Test jede Zeile mitlesen und belegen kann, dass kein
/// Geheimnis darunter ist (B-822: „Token nie in Fehlern oder Logs").
///
/// Im Betrieb schreibt jede Zeile über `Logger` mit `privacy: .public`. Das ist vertretbar, weil
/// hier **ausschließlich Zustandsübergänge** stehen — siehe `KeyVendingLog`.
struct VendingLog: Sendable {
    let info: @Sendable (String) -> Void
    let error: @Sendable (String) -> Void

    init(logger: Logger) {
        info = { message in logger.info("\(message, privacy: .public)") }
        error = { message in logger.error("\(message, privacy: .public)") }
    }

    init(
        info: @escaping @Sendable (String) -> Void,
        error: @escaping @Sendable (String) -> Void
    ) {
        self.info = info
        self.error = error
    }
}

/// **Alles, was den Abhol-Ablauf von der Art seines Geheimnisses unterscheidet** (B-822).
///
/// Der Ablauf selbst — Challenge, Bescheinigung beziehungsweise Assertion, Wiederholungspausen,
/// Halt bei gesperrt — steht nur
/// einmal in `MetadataKeyVendor`. Eine zweite Kopie einer Sicherheitsfolge läuft auseinander.
///
/// Was sich unterscheidet, steht hier: wo das Geheimnis liegt, wie sein Abdruck gebildet wird,
/// welcher Dienstweg es liefert und wo der Merkzettel (`UserDefaults`) seine Werte ablegt.
struct VendedCredentialKind: Sendable {
    let stateKeys: VendedKeyState.Keys
    let log: VendingLog
    /// Das aktuell hinterlegte Geheimnis, falls eines da ist.
    let stored: @Sendable () -> String?
    let save: @Sendable (String) throws -> Void
    let discard: @Sendable () -> Void
    /// Abdruck eines Geheimnisses — nie das Geheimnis selbst.
    let fingerprint: @Sendable (String) -> String
    let challenge: @Sendable () async throws -> String
    /// Der Abdruck eines abgelehnten Geheimnisses bleibt im Vendor (`rejectedFingerprint`) und reist
    /// bewusst nicht an die Netzgrenze — `/v1` kennt kein solches Feld.
    let attest:
        @Sendable (_ keyID: String, _ challenge: String, _ attestation: Data) async throws -> VendedSecret
    let requestWithAssertion:
        @Sendable (_ keyID: String, _ challenge: String, _ assertion: Data) async throws -> VendedSecret
    /// Meldet, dass sich der Haltegrund des Vendors **geändert** hat (B-822, PR 5b), damit eine
    /// offene Einstellungsseite ihren Hinweis neu liest. Bekommt die `UserDefaults` des Vendors.
    /// Voreinstellung: nichts.
    var noteHaltChange: @Sendable (UserDefaults) -> Void = { _ in }
}

/// Holt ein zentral ausgeliefertes Geheimnis — in 2.0 den TMDB-Schlüssel
/// (`/v1`) — ab und legt es im Schlüsselbund ab.
///
/// **Was dieser Typ ausdrücklich nicht tut:** blockieren. Der Abruf läuft im
/// Hintergrund; bis er durch ist, verhält sich die App wie ohne Schlüssel. Kein
/// Ladebalken, kein Dialog, keine Fehlermeldung beim ersten Start ohne Netz —
/// nur später von selbst Poster.
///
/// Ein Actor, weil App-Start, Rückkehr in den Vordergrund und ein
/// Wiederholungslauf gleichzeitig anfordern können. Ohne Einzelspur zählte der
/// Dienst eine Installation mehrfach und zwei Schreibvorgänge träfen dieselbe
/// Ablage.
///
/// **Ursprünglich der `TMDBKeyVendor` (B-822, PR 2 löste den Ablauf heraus).** Gebaut wird der Vendor
/// über `init(keyTransport:…)` (TMDB, B-902 PR 3); der TheTVDB-Weg entfiel im selben PR.
public actor MetadataKeyVendor {
    /// Wachsende Pausen nach Fehlschlägen. Der letzte Wert gilt danach dauerhaft.
    static let backoff: [TimeInterval] = [30, 120, 480, 1800]
    /// So oft darf eine abgelehnte Bescheinigung wiederholt werden, dann ist bis
    /// zum nächsten App-Start Schluss.
    ///
    /// `untrusted` ist kein Netzproblem: Wenn Apples Nachweis nicht überzeugt,
    /// überzeugt er beim vierten Mal auch nicht. Ihn wie einen Netzfehler ewig
    /// alle 30 Minuten zu wiederholen widerspräche der eigenen Zusage im
    /// Fehlervertrag — und belastete Gerät und Dienst ohne Aussicht.
    static let untrustedAttemptLimit = 3

    private let kind: VendedCredentialKind
    private let attestation: any AttestationProviding
    private let defaultsBox: DefaultsBox
    private let now: @Sendable () -> Date
    /// **Die Freigabe zwischen den Netzschritten** (B-824): Wird vor dem Start und vor jedem Schritt
    /// gefragt, der den Dienst oder Apple kontaktiert (Challenge, Schlüssel, Bescheinigung/Assertion,
    /// Abruf). Wer zwischendurch ausschaltet, startet keinen weiteren Schritt; ein Abbruch ist kein
    /// Fehlschlag. Vorgabe: immer frei.
    private let isAllowed: @Sendable () -> Bool
    /// **Reset-Epoche**: Ein Reset während eines laufenden Abrufs darf danach nichts
    /// mehr nachtragen lassen, auch wenn die Antwort erst nach der Freigabe eintrifft. Der Abruf merkt
    /// sich den Wert beim Start; jeder Schreib- und Netzschritt prüft, dass er unverändert ist.
    private let resetEpoch: @Sendable () -> UInt64
    private var runEpoch: UInt64 = 0
    /// Führt einen Schreibblock nur aus, wenn seit der gegebenen Epoche kein Reset begann, und zwar
    /// atomar gegenüber dem Setzen der Sperre (`ActivityQuiesce.performGuardedWrite`).
    /// `false`: nicht ausgeführt. Vorgabe (Tests): immer ausführen.
    private let guardedWrite: @Sendable (_ epoch: UInt64, _ body: () throws -> Void) throws -> Bool

    /// Der laufende Abruf. Solange er da ist, hängen sich weitere Anfragen an,
    /// statt einen zweiten zu starten.
    private var defaults: UserDefaults { defaultsBox.defaults }

    private var inFlight: Task<Void, Never>?
    private var failureCount = 0
    private var untrustedCount = 0
    private var nextAttemptNotBefore: Date?
    /// Abdruck des Geheimnisses, das der Anbieter zurückgewiesen hat und das noch nicht ersetzt ist.
    /// Solange er gesetzt ist, geht er mit jedem Abruf an den Dienst, und ein Abruf, der **dasselbe** Geheimnis zurückbringt, gilt nicht als Erholung.
    /// Nur im Speicher: Nach einem Neustart ist das abgelehnte Geheimnis ohnehin verworfen, und eine
    /// erneute Ablehnung meldet es von vorn.
    private var rejectedFingerprint: String?
    /// Endgültig für diesen Start: gesperrt oder Echtheitsprüfung nicht verfügbar.
    ///
    /// **Seit B-794 nach außen lesbar.** Vorher merkte sich der Abhol-Weg das Aufgeben hier und
    /// niemand las es — wer keinen Schlüssel bekam, sah keine Meldung, sondern nur fehlende
    /// Inhalte. Ob daraus ein sichtbarer Hinweis wird, entscheidet `KeyVendingNoticeRule`; ein
    /// gesetzter Wert allein reicht dafür nicht.
    public var haltedReason: KeyVendingError? {
        stateEpoch == resetEpoch() ? storedHalt : nil
    }
    private var storedHalt: KeyVendingError?
    /// **Epoche des flüchtigen Zustands**: Halt, Pause, Zähler und gemerkter Abdruck
    /// gehören zu der Epoche, in der sie entstanden. Beginnt ein Reset, gelten sie nicht mehr — beim
    /// Lesen (`haltedReason`) und beim nächsten Einstieg (`rolloverIfNeeded`), egal in welcher
    /// Reihenfolge ein spät eintreffendes Ergebnis und der Reset sich überholen.
    private var stateEpoch: UInt64 = 0

    init(
        kind: VendedCredentialKind,
        attestation: any AttestationProviding,
        defaults: DefaultsBox = DefaultsBox(),
        now: @escaping @Sendable () -> Date = Date.init,
        isAllowed: @escaping @Sendable () -> Bool = { true },
        resetEpoch: @escaping @Sendable () -> UInt64 = { 0 },
        guardedWrite: @escaping @Sendable (UInt64, () throws -> Void) throws -> Bool = { _, body in
            try body()
            return true
        }
    ) {
        self.kind = kind
        self.attestation = attestation
        self.defaultsBox = defaults
        self.now = now
        self.isAllowed = isAllowed
        self.resetEpoch = resetEpoch
        self.guardedWrite = guardedWrite
    }

    /// Der einzige Einstieg. Mehrfache Aufrufe sind ausdrücklich erlaubt und
    /// billig: Was nicht nötig ist, passiert nicht.
    public func refreshIfNeeded() async {
        kind.log.info("refreshIfNeeded aufgerufen")
        // Die Epoche **einmal** lesen: Derselbe Wert bindet den Zustand und den
        // Abruf. Beginnt danach ein Reset, scheitert der Abruf an `checkAllowed` und entwertet sich.
        let epoch = resetEpoch()
        rolloverIfNeeded(to: epoch)
        if let existing = inFlight {
            await existing.value
            return
        }
        guard isAllowed() else {
            kind.log.info("kein Versuch: nicht freigegeben")
            return
        }
        guard shouldAttempt() else {
            let halt = String(describing: haltedReason)
            let pause = String(describing: nextAttemptNotBefore)
            kind.log.info("kein Versuch: halt=\(halt) pause=\(pause)")
            return
        }

        runEpoch = epoch
        let task = Task { await self.performRefresh() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Verwirft das zentral ausgelieferte Geheimnis und holt ein neues — für den Fall, dass der
    /// Anbieter (TMDB) es selbst zurückweist.
    ///
    /// - Parameter fingerprint: Abdruck des Geheimnisses, das abgelehnt wurde.
    ///   Passt er nicht mehr zum hinterlegten, war die Meldung veraltet und es
    ///   passiert **nichts**.
    ///
    /// Ohne diesen Abgleich entsteht ein Wettlauf: Mehrere mit dem alten
    /// Schlüssel gestartete Anfragen laufen nacheinander in den Fehler. Die
    /// erste holt einen frischen — und jede weitere wirft ihn sofort wieder weg.
    /// Die Einzelspur hilft dagegen nicht: Sie fasst überlappende Abrufe
    /// zusammen, nicht nacheinander eintreffende Altmeldungen.
    ///
    /// **Ablehnung (B-822; B-902).** Der Dienst liefert unter `/v1` immer den
    /// hinterlegten Schlüssel aus — auch einen, den TMDB inzwischen entwertet hat. Der Vendor merkt
    /// sich deshalb den Abdruck des abgelehnten Geheimnisses (der Dienstweg darf ihn mitschicken;
    /// `/v1` tut es nicht), bis der Dienst ein **anderes** liefert:
    ///
    /// - Die Meldung löst genau eine Runde sofort aus (auch innerhalb einer Wiederholungspause).
    /// - Kommt dasselbe Geheimnis zurück, wird es **nicht** abgelegt. Es gilt als Fehlschlag mit
    ///   Wiederholungspause und nicht als Erholung; ein Tausch im Dienst greift beim nächsten Versuch.
    /// - Weitere Meldungen zum selben Abdruck tun nichts mehr: Das Geheimnis ist verworfen, in der Ablage
    ///   passt kein Abdruck mehr dazu. Eine Welle verspäteter 401 löst also keinen Sturm aus.
    public func discardAndRefresh(matching fingerprint: String) async {
        rolloverIfNeeded(to: resetEpoch())
        // Während eines Resets weder merken noch verwerfen: Ein gemerkter Abdruck ohne
        // Verwerfen ließe den Vendor einen später unverändert gelieferten Schlüssel abweisen.
        guard isAllowed() else { return }
        let current = kind.stored()
        guard let current, kind.fingerprint(current) == fingerprint else { return }
        await discardAndRefresh(rejecting: fingerprint)
    }

    /// Verwirft ohne Abgleich. Nur für Aufrufer, die die Herkunft bereits
    /// sichergestellt haben.
    func discardAndRefresh(rejecting fingerprint: String? = nil) async {
        // Während eines Resets nichts anfassen: Der Reset räumt selbst, ein Verwerfen schriebe Merker.
        guard isAllowed() else { return }
        let defaults = defaults
        let discarded = (try? guardedWrite(resetEpoch()) { [kind] in
            kind.discard()
            var state = VendedKeyState.load(from: defaults, keys: kind.stateKeys)
            state.fetchedAt = nil
            state.save(to: defaults, keys: kind.stateKeys)
        }) ?? false
        // Nicht verworfen (Reset dazwischen): auch keinen Abdruck merken, sonst wiese der Vendor einen
        // später unverändert gelieferten Schlüssel ab. Gemerkt wird erst nach dem Verwerfen.
        guard discarded else { return }
        if let fingerprint { rejectedFingerprint = fingerprint }
        failureCount = 0
        untrustedCount = 0
        nextAttemptNotBefore = nil
        await refreshIfNeeded()
    }

    // MARK: - Entscheidung

    private func shouldAttempt() -> Bool {
        if storedHalt != nil { return false }
        if let notBefore = nextAttemptNotBefore, now() < notBefore { return false }
        let hasKey = kind.stored()?.isEmpty == false
        return VendedKeyState.load(from: defaults, keys: kind.stateKeys).needsRefresh(hasKey: hasKey, now: now())
    }

    private func performRefresh() async {
        guard attestation.isSupported else {
            kind.log.error("Echtheitspruefung auf diesem Geraet nicht verfuegbar")
            halt(.unsupported)
            return
        }
        kind.log.info("Versuch startet")
        do {
            let vended = try await fetch()
            if let rejected = rejectedFingerprint, kind.fingerprint(vended.value) == rejected {
                // Der Dienst hat (noch) nichts Neues: Er liefert dasselbe Geheimnis, das der Anbieter
                // gerade zurückwies. Ablegen hieße, es erneut zu benutzen und beim nächsten 401 eine
                // neue Runde auszulösen; als frisch zu verbuchen hieße, bis zum Ablauf nie wieder
                // nachzufragen. Stattdessen: nichts ablegen, Wiederholungspause, mit der Meldung neu.
                kind.log.info("Abruf lieferte das abgelehnte Geheimnis erneut, nicht abgelegt")
                scheduleRetry()
                return
            }
            // Freigabe während des letzten Schritts entzogen: nichts mehr ablegen. Prüfung und
            // Schreiben sind gegenüber dem Reset atomar (`writeGuarded`).
            let fetchedAt = now()
            try writeGuarded { [kind, defaults] in
                try kind.save(vended.value)
                var state = VendedKeyState.load(from: defaults, keys: kind.stateKeys)
                state.fetchedAt = fetchedAt
                state.expiresIn = vended.expiresIn
                state.save(to: defaults, keys: kind.stateKeys)
            }
            rejectedFingerprint = nil
            failureCount = 0
            untrustedCount = 0
            nextAttemptNotBefore = nil
            kind.log.info("Schluessel abgeholt und abgelegt")
        } catch is CancellationError {
            // B-612: Ein Abbruch ist kein Fehlschlag. Er zählt nicht in die Wiederholungspausen,
            // setzt keinen Halt und rührt `untrustedCount` nicht an — der nächste Anlass versucht
            // es sofort wieder. Als `unavailable` verbucht, hätte ein weggewischter App-Start
            // eine Pause von 30 Sekunden ausgelöst.
            kind.log.info("Abruf abgebrochen")
        } catch let error as KeyVendingError {
            kind.log.error("Abruf gescheitert: \(String(describing: error))")
            guard isCurrentRun() else { return }
            handle(error)
        } catch {
            kind.log.error(
                "Abruf gescheitert (fremder Fehler): \((error as NSError).domain) \((error as NSError).code)"
            )
            guard isCurrentRun() else { return }
            handle(.unavailable)
        }
    }

    /// Verwirft den flüchtigen Zustand einer früheren Epoche (siehe `stateEpoch`).
    private func rolloverIfNeeded(to current: UInt64) {
        guard current != stateEpoch else { return }
        stateEpoch = current
        storedHalt = nil
        failureCount = 0
        untrustedCount = 0
        nextAttemptNotBefore = nil
        rejectedFingerprint = nil
    }

    /// Ein Ergebnis — auch ein Fehler — zählt nur, wenn seit dem Start dieses Abrufs kein Reset
    /// begann: Ein 403 von vor dem Reset darf danach keinen Halt setzen.
    private func isCurrentRun() -> Bool {
        let current = isAllowed() && resetEpoch() == runEpoch
        if !current { kind.log.info("Ergebnis von vor einem Reset verworfen") }
        return current
    }

    private func handle(_ error: KeyVendingError) {
        switch error {
        case .blocked, .unsupported:
            // Warten hilft hier nicht. Einen Ausweg über einen eigenen Schlüssel
            // gibt es nicht (siehe `KeyVendingNoticeRule`).
            halt(error)
        case .untrusted:
            untrustedCount += 1
            guard untrustedCount < Self.untrustedAttemptLimit else {
                halt(.untrusted)
                return
            }
            scheduleRetry()
        case .unavailable, .throttled:
            scheduleRetry()
        }
    }

    /// Setzt den Haltegrund und meldet **nur einen echten Wechsel** nach außen. Ein erneut gesetzter
    /// gleicher Grund ändert die Auskunft nicht und löst kein Neuladen der Oberfläche aus.
    private func halt(_ reason: KeyVendingError) {
        guard storedHalt != reason else { return }
        storedHalt = reason
        let defaults = defaults
        _ = try? guardedWrite(runEpoch) { [kind] in kind.noteHaltChange(defaults) }
    }

    private func scheduleRetry() {
        failureCount += 1
        let index = min(failureCount - 1, Self.backoff.count - 1)
        nextAttemptNotBefore = now().addingTimeInterval(Self.backoff[index])
    }

    // MARK: - Ablauf

    /// Bricht vor einem Netzschritt ab, wenn die Freigabe inzwischen fehlt.
    private func checkAllowed() throws {
        guard isAllowed(), resetEpoch() == runEpoch else { throw CancellationError() }
    }

    /// Schreibt nur im laufenden, ungestörten Abruf — sonst `CancellationError` (kein Fehlschlag).
    private func writeGuarded(_ body: () throws -> Void) throws {
        guard isAllowed(), try guardedWrite(runEpoch, body) else { throw CancellationError() }
    }

    private func fetch() async throws -> VendedSecret {
        var state = VendedKeyState.load(from: defaults, keys: kind.stateKeys)

        if let keyID = state.attestKeyID {
            do {
                return try await requestWithAssertion(keyID: keyID)
            } catch KeyVendingError.untrusted {
                // Der Dienst kennt diese Installation nicht mehr — etwa weil ihr
                // Eintrag abgelaufen ist. Dann bescheinigt sie sich neu, statt in
                // eine Wiederholungsschleife zu laufen, die nie gelingen kann.
                state.attestKeyID = nil
                try writeGuarded { [state, kind, defaults] in state.save(to: defaults, keys: kind.stateKeys) }
            }
        }

        // Zuerst die Challenge, dann der Nachweis. Andersherum sieht der Dienst
        // bei einem Fehler in Apples Schluesselerzeugung ueberhaupt nichts —
        // und "keine Anfrage" ist von "Dienst kaputt" nicht zu unterscheiden.
        try checkAllowed()
        let challenge = try await kind.challenge()
        kind.log.info("Challenge erhalten")
        try checkAllowed()
        let keyID = try await attestation.generateKey()
        kind.log.info("Geraeteschluessel erzeugt")
        try checkAllowed()
        let attested = try await attestation.attestKey(keyID, clientDataHash: Self.hash(challenge))
        kind.log.info("Bescheinigung erzeugt")
        try checkAllowed()
        let vended = try await kind.attest(keyID, challenge, attested)

        state.attestKeyID = keyID
        try writeGuarded { [state, kind, defaults] in state.save(to: defaults, keys: kind.stateKeys) }
        return vended
    }

    private func requestWithAssertion(keyID: String) async throws -> VendedSecret {
        try checkAllowed()
        let challenge = try await kind.challenge()
        try checkAllowed()
        let assertion = try await attestation.generateAssertion(keyID, clientDataHash: Self.hash(challenge))
        try checkAllowed()
        return try await kind.requestWithAssertion(keyID, challenge, assertion)
    }

    /// Apple signiert den SHA-256 der Client-Daten. Der Dienst bildet denselben
    /// Wert über die von ihm ausgegebene Zeichenkette — beide Seiten müssen
    /// exakt dasselbe hashen, sonst schlägt jede Prüfung fehl, und zwar so, wie
    /// eine gefälschte Signatur aussieht.
    static func hash(_ challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }
}
