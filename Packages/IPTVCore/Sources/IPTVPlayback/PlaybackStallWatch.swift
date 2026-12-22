import Foundation

/// **Erkennt einen versiegten Film und sagt, wann neu anzusetzen ist** (B-819).
///
/// Gemessen am 2. Nov. 2026: Teilen sich zwei Verbindungen einen Anbieter-Zugang, liefert der
/// Anbieter dem Film keine Daten mehr. Die Verbindung bleibt dabei offen, VLC wartet still, und
/// das Bild friert ein, sobald der Puffer leer ist. Erst „Fortsetzen" von Hand, also eine neue
/// Verbindung ab derselben Stelle, half. Genau das löst diese Regel selbst aus.
///
/// **Gemessen wird nur die echte VLC-Uhr**, nie die Ersatzuhr aus B-509: Die läuft per Wanduhr
/// weiter und würde einen Stillstand verdecken. Liefert ein Titel nie eine brauchbare Uhr, meldet
/// der Aufrufer `isEligible == false`, und es gibt keine Selbstheilung.
///
/// Reiner Wert ohne Uhr und ohne Player, damit jede Entscheidung im Test nachvollziehbar ist.
public struct PlaybackStallWatch: Sendable, Equatable {
    /// So lange darf die Uhr bei gewollter Wiedergabe stehen, bevor neu angesetzt wird. Länger als
    /// ein gewöhnliches Nachpuffern, kürzer als die Geduld beim Zuschauen.
    public static let stallThreshold: TimeInterval = 10
    /// So viele Neuansätze ohne jeden Fortschritt dazwischen, dann wird aufgegeben. Ein Anbieter,
    /// der dauerhaft verweigert, soll nicht endlos neue Verbindungen bekommen (B-664).
    public static let maxRecoveriesWithoutProgress = 3
    /// Kleinere Bewegungen der Uhr zählen nicht als Fortschritt.
    public static let progressTolerance: TimeInterval = 0.5

    public enum Decision: Sendable, Equatable {
        case none
        case recover
        case giveUp
    }

    private var lastPosition: TimeInterval?
    private var lastProgressUptime: TimeInterval?
    /// Weiteste bestätigte Stelle. Nur ein Schritt darüber hinaus gilt als echter Fortschritt; ein
    /// Rücksprung nach dem Neuansatz und das erneute Erreichen derselben Stelle zählen nicht,
    /// sonst ließe sich die Grenze der Neuansätze endlos unterlaufen.
    private var furthestPosition: TimeInterval?
    public private(set) var recoveriesWithoutProgress = 0
    private var hasGivenUp = false

    public init() {}

    /// Eine Probe. `isEligible` fasst zusammen, ob gerade Wiedergabe gewollt ist und gemessen
    /// werden darf: Film statt Live, nicht pausiert, nicht beendet, Uhr für diesen Titel brauchbar.
    public mutating func observe(
        position: TimeInterval?, isEligible: Bool, nowUptime: TimeInterval
    ) -> Decision {
        guard isEligible else {
            restartTimer(nowUptime: nowUptime, position: position)
            return .none
        }
        guard !hasGivenUp else { return .none }
        guard let lastProgressUptime else {
            restartTimer(nowUptime: nowUptime, position: position)
            return .none
        }
        if let position, let lastPosition, abs(position - lastPosition) > Self.progressTolerance {
            if position > (furthestPosition ?? -.infinity) + Self.progressTolerance {
                recoveriesWithoutProgress = 0
            }
            furthestPosition = max(furthestPosition ?? position, position)
            restartTimer(nowUptime: nowUptime, position: position)
            return .none
        }
        if lastPosition == nil, let position {
            self.lastPosition = position
            furthestPosition = max(furthestPosition ?? position, position)
        }
        guard nowUptime - lastProgressUptime >= Self.stallThreshold else { return .none }
        guard recoveriesWithoutProgress < Self.maxRecoveriesWithoutProgress else {
            hasGivenUp = true
            return .giveUp
        }
        recoveriesWithoutProgress += 1
        self.lastProgressUptime = nowUptime
        return .recover
    }

    /// Ein Sprung des Nutzers ist eine neue Absicht: Die weiteste Stelle gilt ab dem Ziel neu, und
    /// die Neuansätze zählen wieder von vorn. Der Anker hängt am Ziel, nicht an der nächsten Probe:
    /// Bis zur Landung kann VLC noch die alte Stelle melden. Der Aufrufer
    /// reicht solche Proben deshalb bis zur bestätigten Landung als `nil` durch.
    public mutating func noteUserSeek(to target: TimeInterval, nowUptime: TimeInterval) {
        furthestPosition = target
        recoveriesWithoutProgress = 0
        restartTimer(nowUptime: nowUptime, position: nil)
    }

    /// Ein Neuansatz aus anderem Anlass als dem Stillstand — das Ende eines Wiedergabelaufs ohne
    /// Titelende (B-930 V1.3) — zählt **gegen dieselbe Obergrenze** wie die Neuansätze dieser Regel
    /// (Nutzerentscheid U1: gedeckelt). Die Wartezeit beginnt neu; die Zahl der Neuansätze bleibt, bis
    /// echter Fortschritt über die weiteste Stelle hinaus sie zurücksetzt (`observe`).
    public mutating func noteExternalRecovery(nowUptime: TimeInterval) {
        recoveriesWithoutProgress += 1
        restartTimer(nowUptime: nowUptime, position: nil)
    }

    /// Neuer Titel: alles vergessen, auch ein früheres Aufgeben.
    public mutating func reset() {
        self = PlaybackStallWatch()
    }

    /// Pause, Ende oder ein Sprung beginnen die Wartezeit neu, ohne die Zahl der Neuansätze zu
    /// vergessen. Sonst ließe sich die Grenze durch Antippen der Pause umgehen.
    private mutating func restartTimer(nowUptime: TimeInterval, position: TimeInterval?) {
        lastProgressUptime = nowUptime
        lastPosition = position
        if let position {
            furthestPosition = max(furthestPosition ?? position, position)
        }
    }
}
