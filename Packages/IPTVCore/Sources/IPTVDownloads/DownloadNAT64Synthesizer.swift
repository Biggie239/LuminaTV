import Foundation
import IPTVModels

/// Die Adress-Synthese als Naht (B-676, ADR 0004).
///
/// Sie beantwortet genau eine Frage: Welche IPv6-Adresse gilt in **diesem** Netz für dieses
/// IPv4-Literal? Die Antwort ist netzabhängig und damit flüchtig — sie darf nirgends gespeichert
/// werden und lebt nur im Scope eines Start-Durchlaufs (ADR 0002).
public protocol DownloadAddressSynthesizing: Sendable {
    /// `nil` heißt: keine Synthese. Das ist der Normalfall in jedem Netz ohne NAT64 — und dort ist
    /// es kein Fehler, sondern die richtige Antwort.
    func synthesizedIPv6(forIPv4Literal literal: String, timeout: TimeInterval) async -> String?

    /// **Die Fähigkeitsprüfung vor der Kette** (B-719 PR 1, ①): Bietet dieses Netz überhaupt ein
    /// NAT64-Präfix an? RFC-7050-Discovery über `ipv4only.arpa` — reine DNS-Auflösung, **ohne
    /// Adress-Literal**, denn das Literal ist genau das, was in diesem Netz nicht verbindet
    /// (B-676). `false` ist der Regelfall außerhalb von NAT64 und kein Fehler.
    func offersNAT64Prefix(timeout: TimeInterval) async -> Bool
}

/// Die Synthese über `getaddrinfo` — die Produktionsfassung.
///
/// **Warum `getaddrinfo` und nicht eine eigene NAT64-Erkennung:** Apple dokumentiert genau diesen
/// Weg für DNS64/NAT64-Netze, und er ist **selbstklassifizierend**. Auf einem Netz ohne NAT64 kommt
/// schlicht eine v4-Adresse zurück, die hier verworfen wird; der Heilweg endet dann folgenlos im
/// sichtbaren Rückfall. Eine eigene Erkennung wäre eine zusätzliche, fehlbare Behauptung über das
/// Netz — und wir hätten sie an genau der Stelle, an der eine Fehleinschätzung eine falsche Adresse
/// erzeugt.
///
/// **`AI_NUMERICHOST` ist ausdrücklich verboten** und steht deshalb hier als Verbot statt gar nicht:
/// Es unterdrückt die Synthese, um die es geht — die Auflösung gäbe das Literal unverändert zurück
/// und der ganze Heilweg wäre ein teurer No-op.
///
/// **`getaddrinfo` blockiert seinen Thread.** Der Aufruf läuft deshalb abseits jedes Aktors, und
/// die Frist gibt die Antwort auf, statt auf sie zu warten: Abbrechen lässt sich ein blockierender
/// C-Aufruf nicht, aber niemand muss auf ihn warten.
public struct DownloadNAT64Synthesizer: DownloadAddressSynthesizing {

    public init() {}

    public func synthesizedIPv6(
        forIPv4Literal literal: String, timeout: TimeInterval
    ) async -> String? {
        // Kein Vertrauen in die Aufrufstelle: Was hier hineingeht, ist ein striktes Literal — sonst
        // stünde eine beliebige Zeichenkette in einer Namensauflösung, die dann tatsächlich das
        // Netz befragen könnte.
        guard DownloadAddressSynthesis.isStrictIPv4Literal(literal) else { return nil }
        return await Self.firstIPv6Address(for: literal, timeout: timeout)
    }

    /// Der Hostname, gegen den RFC 7050 seine Discovery vorschreibt — bewusst ohne Adress-Literal
    /// (B-719 PR 1, ①): Dieser Name hat selbst keine AAAA-Einträge; ein NAT64-Resolver synthetisiert
    /// sie ihm trotzdem, ein Netz ohne NAT64 liefert dagegen gar nichts.
    private static let discoveryHostname = "ipv4only.arpa"

    public func offersNAT64Prefix(timeout: TimeInterval) async -> Bool {
        await Self.firstIPv6Address(for: Self.discoveryHostname, timeout: timeout) != nil
    }

    /// Die erste v6-Adresse für einen Hostnamen oder ein striktes Literal — derselbe blockierende
    /// Aufruf, für beide Aufrufer geteilt, damit die Rennen-gegen-die-Frist-Konstruktion nur einmal
    /// im Modul steht.
    private static func firstIPv6Address(for hostname: String, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { continuation in
            let gate = FirstAnswer(continuation)
            // **Unstrukturiert und bewusst nicht abgewartet**. Eine Aufgabengruppe wäre
            // hier falsch: Sie wartet beim Verlassen auf **alle** Kinder, und ein blockierender
            // C-Aufruf lässt sich nicht abbrechen. Die Frist hätte dann zwar gewonnen, die Funktion
            // wäre trotzdem hängen geblieben — und mit ihr die beanspruchte Zeile in `preparing`,
            // also die ganze Warteschlange. Genau das, was der Kommentar hier vorher versprach und
            // der Code nicht hielt.
            //
            // Die Aufgabe läuft nach einem Fristablauf weiter, bis `getaddrinfo` zurückkehrt; ihr
            // Ergebnis wird dann verworfen. Aufgeben heißt hier nicht abbrechen, sondern nicht mehr
            // warten.
            Task.detached(priority: .userInitiated) { gate.deliver(lookup(hostname)) }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                gate.deliver(nil)
            }
        }
    }

    /// Wer zuerst kommt, antwortet — **genau einmal.**
    ///
    /// Ein Schloss statt eines Aktors, weil die blockierende Auflösung von einem beliebigen Thread
    /// zurückkehrt und die Fortsetzung ohne Aktor-Wechsel erreichen können muss. Eine
    /// `CheckedContinuation` zweimal fortzusetzen wäre ein Absturz.
    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?

        init(_ continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }

        func deliver(_ address: String?) {
            let pending: CheckedContinuation<String?, Never>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(returning: address)
        }
    }

    /// Der blockierende Teil. Ausschließlich hier, ausschließlich synchron.
    ///
    /// `AF_UNSPEC` plus `AI_DEFAULT` ist die dokumentierte Kombination: Sie liefert auf einem
    /// NAT64-Netz die synthetisierte v6-Adresse und sonst die v4-Adresse. Genommen wird die **erste
    /// v6-Adresse** der Liste; alles andere wird verworfen, denn eine v4-Antwort ist genau der
    /// Fall, in dem nichts zu heilen ist.
    ///
    /// **Für zwei Aufrufer geteilt** (B-719 PR 1): mit einem IPv4-Literal für den Heilweg selbst,
    /// mit `ipv4only.arpa` für die Fähigkeitsprüfung davor. Beide fragen dieselbe Frage — „welche
    /// v6-Adresse gilt für diesen Namen in diesem Netz?" —, nur der Name ist verschieden.
    private static func lookup(_ hostname: String) -> String? {
        var hints = addrinfo(
            ai_flags: AI_DEFAULT,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(hostname, nil, &hints, &result) == 0, let head = result else { return nil }
        defer { freeaddrinfo(head) }
        var entry: UnsafeMutablePointer<addrinfo>? = head
        while let current = entry {
            defer { entry = current.pointee.ai_next }
            guard current.pointee.ai_family == AF_INET6, let address = current.pointee.ai_addr else {
                continue
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let converted = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sock in
                withUnsafePointer(to: sock.pointee.sin6_addr) { addr in
                    inet_ntop(AF_INET6, addr, &buffer, socklen_t(INET6_ADDRSTRLEN))
                }
            }
            guard converted != nil else { continue }
            // Bis zum Nullzeichen, dann als UTF-8 lesen — `String(cString:)` ist abgekündigt. Die
            // ausfallbare Fassung ist hier die richtige: Eine Adresse, die sich nicht lesen lässt,
            // wird übersprungen statt durch Ersatzzeichen entstellt.
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            guard let text = String(bytes: bytes, encoding: .utf8) else { continue }
            // Die eigene Ausgabe wird geprüft, nicht geglaubt — dieselbe Haltung wie beim
            // Umschreiben der Adresse.
            guard DownloadAddressSynthesis.isIPv6Literal(text) else { continue }
            return text
        }
        return nil
    }
}
