import Foundation
import Network
import Synchronization
import IPTVMetadata
import IPTVSync

/// Übersetzt einen echten `NWPathMonitor`-Pfad in `AutoRefreshPolicy.NetworkState` (B-773/B-774,
/// Plan §1.6/§3.3).
///
/// **Ein zweiter Monitor neben dem der Downloads, bewusst nicht wiederverwendet**
/// (`DownloadService.swift:355-399`, nur iOS): B-771 löst das Download-Modul aus dem Kern — der
/// Kern darf `DownloadNetworkClass` danach nicht mehr importieren. Und die Regel selbst ist eine
/// andere: Anders als bei Downloads zählt hier zusätzlich der Datensparmodus (`isConstrained`)
/// als Ausschlussgrund — ein automatischer Mehrmegabyte-Abruf ist genau das, was Datensparmodus
/// verhindern soll, während Downloads bewusst weiterlaufen dürfen. Für **beide** Plattformen
/// (tvOS hatte bislang gar keine Netzbeobachtung).
///
/// **Der erste Pfadwert kommt asynchron.** `NWPathMonitor` liefert seinen ersten Stand erst über
/// `pathUpdateHandler`, nicht synchron bei `start()`. Ein automatischer Start darf nicht gegen
/// einen leeren Anfangszustand entscheiden — `currentState()` wartet deshalb gedeckelt (2 s);
/// ohne Wert gilt `.offline`, also kein Start (Entscheidung b).
@MainActor
final class NetworkClassMonitor {
    static let shared = NetworkClassMonitor()

    /// Deckel für das Warten auf den ersten Pfadwert (Plan §3.3).
    private static let firstPathTimeout: Duration = .seconds(2)

    private let monitor = NWPathMonitor()
    private var latestPath: NWPath?
    /// Wartende Aufrufe, solange noch kein Pfad vorliegt — geleert und benachrichtigt, sobald
    /// `pathUpdateHandler` zum ersten Mal feuert. Spätere Aufrufe von `currentState()` brauchen
    /// diese Liste nicht mehr, weil `latestPath` dann schon gesetzt ist.
    private var waitersForFirstPath: [(NWPath) -> Void] = []

    /// B-907 PR 5b (G2): Das Freigabefenster des Abschnitts-Dienstes; es bekommt den Netzstand. Gesetzt von
    /// `mirrorOnlineState(into:)`.
    private var onlineMirror: EpisodeSegmentClearance?

    /// Laufnummer der jüngsten übernommenen Pfadmeldung. Die Meldungen kommen seriell von der
    /// Monitor-Warteschlange, ihre Übergabe an den Hauptakteur kann sich aber überholen: Eine ältere Meldung, die
    /// nach einer jüngeren eintrifft, wird verworfen — sonst stünde ein spätes „online“ nach einem jüngeren
    /// „offline“.
    private var lastPathSequence: UInt64 = 0

    /// `startsMonitor: false` gibt es nur für Tests: Sie melden den Netzstand von Hand (`receivedOnlineState`).
    init(startsMonitor: Bool = true) {
        guard startsMonitor else { return }
        // Die Nummer wird auf der (seriellen) Monitor-Warteschlange vergeben, in der Reihenfolge der Meldungen.
        let numbering = PathNumbering()
        monitor.pathUpdateHandler = { [weak self] path in
            let sequence = numbering.next()
            Task { @MainActor in
                self?.receivedPath(path, sequence: sequence)
            }
        }
        monitor.start(queue: DispatchQueue(label: "de.lokalwerk.iptv.autorefresh.path"))
    }

    /// **Meldet den Netzstand an das Freigabefenster** (B-907 PR 5b, G2). Der Monitor ist ein träge erzeugter
    /// Singleton: Ohne einen Zugriff beim Einrichten des Dienstes startete er erst mit einem fälligen Refresh, und
    /// der Pegel bliebe „unbekannt“, also offline. Dieser Aufruf erzeugt ihn (und startet ihn damit) und trägt
    /// einen schon bekannten Pfadwert sofort nach; jeder weitere kommt über `receivedPath`.
    func mirrorOnlineState(into clearance: EpisodeSegmentClearance) {
        onlineMirror = clearance
        if let latestPath { clearance.noteOnline(Self.isOnline(latestPath)) }
    }

    private func receivedPath(_ path: NWPath, sequence: UInt64) {
        // Eine überholte Meldung ändert weder den Spiegel noch `latestPath` noch die Wartenden.
        guard acceptsSequence(sequence) else { return }
        onlineMirror?.noteOnline(Self.isOnline(path))
        latestPath = path
        let waiters = waitersForFirstPath
        waitersForFirstPath = []
        for waiter in waiters { waiter(path) }
    }

    /// Übernimmt die Nummer, wenn sie jünger ist als die zuletzt übernommene.
    private func acceptsSequence(_ sequence: UInt64) -> Bool {
        guard sequence > lastPathSequence else { return false }
        lastPathSequence = sequence
        return true
    }

    /// Meldet den Netzstand an das Fenster. Eigene Methode, weil ein `NWPath` sich in Tests nicht bauen lässt.
    /// Ohne `sequence` zählt die Meldung als die jüngste; mit `sequence` gilt dieselbe Reihenfolgeregel wie für
    /// echte Pfadmeldungen (eine überholte Nummer wird verworfen).
    func receivedOnlineState(_ isOnline: Bool, sequence: UInt64? = nil) {
        guard acceptsSequence(sequence ?? lastPathSequence + 1) else { return }
        onlineMirror?.noteOnline(isOnline)
    }

    private static func isOnline(_ path: NWPath) -> Bool {
        path.status == .satisfied
    }

    /// Liefert die aktuelle Netzklasse — gedeckelt wartend, falls der Monitor noch keinen
    /// ersten Pfad gemeldet hat.
    func currentState() async -> NetworkState {
        if let latestPath { return Self.classify(latestPath) }
        return await withCheckedContinuation { continuation in
            let resumer = SingleResume(continuation)
            waitersForFirstPath.append { path in
                resumer.resume(Self.classify(path))
            }
            Task { @MainActor in
                try? await Task.sleep(for: Self.firstPathTimeout)
                resumer.resume(.offline)
            }
        }
    }

    private static func classify(_ path: NWPath) -> NetworkState {
        guard path.status == .satisfied else { return .offline }
        if path.isExpensive { return .metered }
        if path.isConstrained { return .constrained }
        return .unmetered
    }
}

/// Vergibt die Laufnummern der Pfadmeldungen. Der Handler des Monitors ist `@Sendable` und läuft auf dessen
/// serieller Warteschlange; die Nummer steigt dort in der Reihenfolge der Meldungen.
private final class PathNumbering: Sendable {
    private let counter = Mutex<UInt64>(0)

    func next() -> UInt64 {
        counter.withLock {
            $0 &+= 1
            return $0
        }
    }
}

/// Lässt genau einen der beiden Racer gewinnen — den echten ersten Pfad oder den 2-Sekunden-
/// Deckel. Ohne diese Klammer müsste jeder Aufrufer selbst dafür sorgen, dass die Continuation
/// nicht doppelt aufgelöst wird (Swift-Laufzeitfehler); trifft der Pfad erst NACH dem Deckel ein,
/// verpufft der zweite `resume`-Aufruf hier folgenlos statt abzustürzen.
@MainActor
private final class SingleResume {
    private var continuation: CheckedContinuation<NetworkState, Never>?

    init(_ continuation: CheckedContinuation<NetworkState, Never>) {
        self.continuation = continuation
    }

    func resume(_ state: NetworkState) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: state)
    }
}
