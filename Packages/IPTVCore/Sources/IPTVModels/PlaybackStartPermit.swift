import Foundation

/// **Widerrufbare Startfreigabe eines Wiedergabestarts** (B-907 PR 3b).
///
/// Die Sitzung gibt jedem gebundenen Start eine Freigabe mit. Jede unumkehrbare Wirkung des Starts
/// (Sperrzähler, Download-Pause, Präsenzmeldung, Bitte um Vorfahrt, Vorab-Satz) geschieht **atomar
/// unter dieser Freigabe** (`performIfValid`) und damit an der Schreibstelle, nicht davor. Ist sie
/// widerrufen, geschieht die Wirkung nicht mehr; ein Widerruf, der zurückgekehrt ist, lässt keine
/// neue Wirkung mehr zu.
///
/// Seit B-931 trägt jeder Start der Sitzung eine widerrufbare Freigabe (Serienfolgen über ihre Bindung, Filme und
/// Live bis zur Übernahme der Engine). `.unconditional` bleibt den Wirkungen ohne Start (etwa dem Ende einer
/// Präsenz): Sie gilt immer und läuft den Code vor der Freigabe.
///
/// ## Sperrvertrag
///
/// Das Schloss hinter einer Freigabe ist ein Netz gegen Selbstblockade, kein Werkzeug für Zyklen.
/// Diese vier Regeln halten sie ein:
///
/// - **L1 — Reihenfolge:** Die Freigabe wird **vor** jeder anderen Sperre genommen (zum Beispiel
///   `state` im Transport). Unter einer Sperre oder in einem Aktor-Körper, der eine Sperre hält,
///   wird nie `performIfValid`, `isValid` oder `revoke()` gerufen.
/// - **L2 — Körper:** Der Körper von `performIfValid` ist kurz und synchron. Kein `await`, kein
///   Rückruf in Sitzung oder Handler, kein `revoke()`, kein verschachteltes `performIfValid`.
/// - **L3 — Abbruchhandler:** Ein `onCancel`-Handler ruft nur `PlaybackStartPermitSource.revoke()`.
/// - **L4 — Widerrufender:** Wer `revoke()` ruft, hält keine andere Sperre (etwa der MainActor in
///   `endEpisodeAttempt` oder der Abbruch-Thread). `revoke()` wartet auf einen laufenden Körper.
///
/// `NSRecursiveLock` bleibt nur das Netz gegen eine Selbstblockade des Aufrufers bei Vertragsbruch
/// (dieselbe Sperre noch einmal vom selben Thread); Zyklen zwischen Sperren verhindert L1.
public struct PlaybackStartPermit: Sendable {
    /// `nil` heißt: vorbehaltlos gültig.
    private let source: PlaybackStartPermitSource?

    /// Die Freigabe der ungebundenen Starts: gilt immer, kennt keinen Widerruf.
    public static let unconditional = PlaybackStartPermit(source: nil)

    fileprivate init(source: PlaybackStartPermitSource?) {
        self.source = source
    }

    /// Ob dies die vorbehaltlose Freigabe ist (ungebundener Start).
    public var isUnconditional: Bool { source == nil }

    /// Gehören beide Freigaben zum selben Start? Zwei vorbehaltlose gelten als derselbe (ungebundener) Start;
    /// gebundene sind es nur, wenn sie aus derselben `PlaybackStartPermitSource` stammen. Damit ordnet ein
    /// Leser einen quellweit abgelegten Wert dem Start zu, der ihn geschrieben hat.
    public func isSameStart(as other: PlaybackStartPermit) -> Bool {
        switch (source, other.source) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs === rhs
        default: false
        }
    }

    /// Ob die Freigabe jetzt noch gilt. Eine Momentaufnahme: Wer danach wirkt, nimmt
    /// `performIfValid`, sonst kann der Widerruf dazwischenkommen.
    public var isValid: Bool {
        guard let source else { return true }
        return source.isValid
    }

    /// Führt `body` aus, **solange** die Freigabe gilt, und meldet, ob es lief. Bei einer Freigabe aus
    /// `PlaybackStartPermitSource` hält der Aufruf dafür das Schloss des Widerrufs; `body` folgt L2.
    @discardableResult
    public func performIfValid(_ body: () -> Void) -> Bool {
        guard let source else {
            body()
            return true
        }
        return source.performIfValid(body)
    }
}

/// Die widerrufbare Quelle hinter den Freigaben eines Versuchs. `revoke()` ist einmalig und
/// idempotent: Danach gilt jede ausgestellte Freigabe nicht mehr, auch nicht eine später ausgestellte.
public final class PlaybackStartPermitSource: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var revoked = false

    public init() {}

    /// Eine Freigabe, die gilt, bis diese Quelle widerrufen wird.
    public func permit() -> PlaybackStartPermit {
        PlaybackStartPermit(source: self)
    }

    /// Entwertet alle Freigaben dieser Quelle. Wartet auf einen laufenden Körper von `performIfValid`;
    /// danach läuft keiner mehr. Mehrfaches Rufen ist gefahrlos (L3, L4).
    public func revoke() {
        lock.lock()
        revoked = true
        lock.unlock()
    }

    fileprivate var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !revoked
    }

    fileprivate func performIfValid(_ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !revoked else { return false }
        body()
        return true
    }
}
