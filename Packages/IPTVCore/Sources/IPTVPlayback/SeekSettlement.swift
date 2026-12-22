import Foundation

/// Ein ausgelöster, von VLC noch nicht bestätigter Sprung.
///
/// **Der Fehler, den das behebt** (Gerätebeobachtung 2026-10-09, Apple TV): Nach einem Sprung
/// galt die VLC-Uhr nach festen drei Sekunden wieder als Wahrheit, sobald sie überhaupt lief.
/// Diese Prüfung stammt aus B-509 und beantwortet „ist die Uhr tot?", nicht „ist VLC am Ziel?".
/// Brauchte ein Netzwerk-Sprung länger, bestand der **alte** Wert die Prüfung — und landete in
/// der Anzeige, im Ziel des nächsten Sprungs und im gespeicherten Weiterschauen-Punkt.
///
/// Der Typ ist rein und ohne eigene Zeitquelle (Muster `SeekAccelerator`): Der Aufrufer reicht
/// monotone Zeitstempel herein, damit die Regel ohne Player und ohne Warten testbar bleibt.
public struct PendingSeek: Sendable, Equatable {
    /// Zielposition des Sprungs in Sekunden.
    public let target: TimeInterval
    /// Was VLC unmittelbar vor dem Sprungbefehl meldete — der Wert, der NICHT als Landung zählt.
    public let vlcPositionAtIssue: TimeInterval
    /// Monotoner Zeitstempel des Sprungbefehls (z. B. `ProcessInfo.systemUptime`).
    public let issuedAtUptime: TimeInterval
    /// Wie weit VLC **außerhalb** des Zielkorridors im Wiedergabetempo vorangekommen ist.
    public private(set) var foreignProgress: TimeInterval = 0
    public private(set) var lastForeignPosition: TimeInterval?
    public private(set) var lastForeignUptime: TimeInterval?

    public init(target: TimeInterval, vlcPositionAtIssue: TimeInterval, issuedAtUptime: TimeInterval) {
        self.target = target
        self.vlcPositionAtIssue = vlcPositionAtIssue
        self.issuedAtUptime = issuedAtUptime
    }

    fileprivate mutating func noteForeign(
        position: TimeInterval, uptime: TimeInterval, rateFactor: TimeInterval
    ) {
        defer {
            lastForeignPosition = position
            lastForeignUptime = uptime
        }
        guard let lastForeignPosition, let lastForeignUptime else { return }
        let delta = position - lastForeignPosition
        let plausible = max(uptime - lastForeignUptime, 0) * rateFactor + SeekSettlementPolicy.clockTickSlack
        if delta > 0, delta <= plausible {
            foreignProgress += delta
        } else if delta != 0 {
            // Ein Satz (Zwischenlandung einer Sprungserie) ist kein Abspielen — neu zählen.
            foreignProgress = 0
        }
    }

    /// Die Messfolge ist unterbrochen (tote Uhr): Der Nachweis beginnt von vorn. Sonst gälte der
    /// erste Wert nach der Lücke als Abspielen über die ganze Lücke hinweg.
    fileprivate mutating func interruptForeignEvidence() {
        foreignProgress = 0
        lastForeignPosition = nil
        lastForeignUptime = nil
    }
}

public enum SeekSettlement: Sendable, Equatable {
    /// VLC ist noch nicht angekommen; der Wert trägt den fortgeschriebenen Zustand.
    case pending(PendingSeek)
    /// Die VLC-Uhr gilt wieder.
    case settled
}

/// Wann die VLC-Uhr nach einem Sprung wieder gilt.
///
/// **Invariante:** Sie gilt erst, wenn ihr Wert sich vom Stand vor dem Sprung gelöst hat UND im
/// Zielkorridor liegt. Bis dahin zeigt die Engine das Ziel (bei nie brauchbarer Uhr die Ersatzuhr ab dem Ziel).
///
/// **Bewusst keine Frist.** Eine Wartezeit rät die Sprungdauer des Anbieters — genau daran ist
/// die frühere Drei-Sekunden-Regel gescheitert. Der Zustand endet stattdessen auf zwei Wegen:
/// VLC landet im Korridor, oder VLC spielt nachweislich woanders weiter (abgelehnter oder
/// anders gelandeter Sprung) — dann ist dessen Uhr die Wahrheit.
///
/// **Was der Abspiel-Nachweis nicht kann:** Er sieht nur Proben. Ein langsamer Positionssatz,
/// der zwischen zwei Proben genau so weit reicht wie echtes Abspielen, ist davon nicht zu
/// unterscheiden. Und pausiert der Nutzer nach einer Landung außerhalb des Korridors, bevor
/// der Nachweis voll ist, bleibt der Sprung bis zum Weiterspielen anhängig.
public enum SeekSettlementPolicy {
    /// Spielraum für das Melde-Intervall der VLC-Uhr.
    public static let clockTickSlack: TimeInterval = 0.5
    /// Wie weit vor dem Ziel eine Landung noch zählt (Schlüsselbild-Rastung). Die einzige
    /// gewählte, nicht hergeleitete Zahl — sie entspricht der kleinsten Spulstufe.
    public static let landingTolerance: TimeInterval = 10
    /// Ab so viel Abspielen außerhalb des Korridors gilt der Sprung als nicht ausgeführt.
    public static let foreignProgressLimit: TimeInterval = 3

    /// Was als Fortschritt gespeichert werden darf (`PlaybackEngine.progressEvidenceTime`).
    ///
    /// **Während eines anhängigen Sprungs: nichts.** Das angezeigte Ziel ist ein Wunsch, kein
    /// Stand — ein nie angekommener Sprung kurz vors Ende markierte den Titel sonst als gesehen.
    /// Die Engine-Uhr ist in dem Moment aber auch kein Stand: Sie meldet den Wert VOR dem
    /// Sprung, und beim Fortsetzen eines Films ist das der Anfang — damit überschriebe ein
    /// frühes Verlassen den gespeicherten Weiterschauen-Punkt mit null. Ohne Beleg bleibt
    /// stehen, was zuletzt gespeichert wurde.
    ///
    /// **Ausnahme tote Uhr (B-509):** Dort endet ein Sprung nie durch Bestätigung. Ohne die
    /// Ausnahme speicherte ein solcher Titel nach dem ersten Sprung nie wieder Fortschritt.
    /// Sie hängt daran, ob die Uhr für dieses Medium JE brauchbar war — nicht an der aktuellen
    /// Probe: Eine vorübergehende Lücke gäbe sonst genau das unbestätigte Ziel wieder frei.
    public static func progressEvidence(
        displayed: PlaybackTime?, clockEverUsable: Bool, seekPending: Bool
    ) -> PlaybackTime? {
        seekPending && clockEverUsable ? nil : displayed
    }

    /// Ob ein gemeldetes Ende zählt — das Ende-Gate (B-812) mit einer Vorbedingung.
    ///
    /// `PlaybackEndedGate` deutet eine fehlende Probe als „Position unbekannt, dem Ende
    /// vertrauen". Während eines anhängigen Sprungs auf einem Medium mit funktionierender Uhr
    /// heißt eine fehlende Probe aber etwas anderes: Es gibt gerade keinen Beleg, und das
    /// angezeigte Ziel ist keiner. Dann zählt das Ende nicht — sonst
    /// machte eine Uhrlücke kurz nach einem Sprung vors Ende ein Fehl-Ende zum echten.
    public static func acceptsEnded(
        sample: PlaybackTime?, seekPending: Bool, clockEverUsable: Bool
    ) -> Bool {
        if seekPending, clockEverUsable, sample == nil { return false }
        return PlaybackEndedGate.acceptsEnded(sample)
    }

    /// - Parameter vlcPosition: `nil` heißt tote Uhr im Sinne von B-509.
    public static func evaluate(
        _ pending: PendingSeek, vlcPosition: TimeInterval?,
        nowUptime: TimeInterval, rateFactor: Float
    ) -> SeekSettlement {
        guard let vlcPosition, vlcPosition.isFinite, nowUptime.isFinite,
              pending.target.isFinite, pending.vlcPositionAtIssue.isFinite,
              pending.issuedAtUptime.isFinite, rateFactor.isFinite, rateFactor > 0 else {
            var interrupted = pending
            interrupted.interruptForeignEvidence()
            return .pending(interrupted)
        }
        let rate = TimeInterval(rateFactor)
        let elapsed = max(nowUptime - pending.issuedAtUptime, 0)
        // Zur Seite des Ausgangspunkts zählt höchstens der halbe Weg — sonst läge der alte Wert
        // selbst im Korridor. Das gilt in BEIDE Richtungen: Nach einem Rückwärtssprung liegt der
        // alte Stand ÜBER dem Ziel.
        let distance = abs(pending.target - pending.vlcPositionAtIssue)
        let towardOldValue = min(landingTolerance, distance / 2)
        let cameFromAbove = pending.vlcPositionAtIssue > pending.target
        // Nach oben wächst der Korridor mit dem Abspielen seit der Landung — aber gedeckelt. Ohne
        // Deckel machte bloßes Warten jeden eingefrorenen Wert oberhalb des Ziels zur Landung.
        // Was darüber hinausgeht, braucht den Abspiel-Nachweis unten.
        let playedSinceLanding = min(elapsed * rate, landingTolerance)
        let lowerBound = pending.target - (cameFromAbove ? landingTolerance : towardOldValue)
        let upperBound = pending.target
            + (cameFromAbove ? min(playedSinceLanding, towardOldValue) : playedSinceLanding + clockTickSlack)
        let leftTheOldValue = abs(vlcPosition - pending.vlcPositionAtIssue) > clockTickSlack

        if leftTheOldValue, vlcPosition >= lowerBound, vlcPosition <= upperBound {
            return .settled
        }
        var updated = pending
        updated.noteForeign(position: vlcPosition, uptime: nowUptime, rateFactor: rate)
        return updated.foreignProgress >= foreignProgressLimit ? .settled : .pending(updated)
    }
}
